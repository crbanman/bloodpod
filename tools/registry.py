"""Build the kernel slot table, link arguments and packed boot bundle in the same order."""
import json
from pathlib import Path
import re
import struct
import subprocess
import sys

APP_BYTES = 256 * 1024
DATA_WORDS = 16 * 1024
INSTALL_LIMIT = 4

ROUTES = {
    "home.console": ("CONSOLE", "0"),
    "home.system": ("SYSTEM", "0"),
    "deck.panel": ("DECK", "PANEL_VIEW"),
    "deck.stats": ("DECK", "CPU_VIEW"),
}
SERVICES = ("Display", "Input", "Timer", "Telemetry", "SystemInfo", "Backlight", "Frames", "MultiTouch", "Fullscreen", "Motion", "Arena", "Gpu", "Audio", "Surface")
TABLE = Path("kernel/registry.blood")


def tag(app):
    return int.from_bytes(app["tag"].encode("ascii"), "little")


def validate(apps):
    if not 1 <= len(apps) <= 15 - INSTALL_LIMIT:
        sys.exit("Reserve two of the fifteen grid slots for RAM installs")
    routes = [a["route"] for a in apps if a["route"] != "grid"]
    if len(set(routes)) != len(routes):
        sys.exit("Duplicate shell route")
    for key in ("name", "entry", "tag"):
        if len({a[key] for a in apps}) != len(apps):
            sys.exit(f"Duplicate app {key}")
    for app in apps:
        name, route, needs = app["name"], app["route"], set(app["needs"])
        if (name in ("deck", "files") or not re.fullmatch("[a-z][a-z0-9_]*", name)
                or not re.fullmatch("[a-z][a-z0-9_]*_main", app["entry"])
                or not re.fullmatch("[A-Z0-9]{4}|", app["tag"])
                or route not in (*ROUTES, "grid")):
            sys.exit(f"Invalid app definition for {name}")
        if ("Display" not in needs or needs.difference(SERVICES) or len(needs) != len(app["needs"])
                or ("Telemetry" in needs) != route.startswith("deck.")
                or (needs & {"SystemInfo", "Backlight"} and route != "home.system")
                or (needs & {"Frames", "MultiTouch", "Fullscreen", "Motion", "Arena", "Gpu", "Audio", "Surface"} and route != "grid")
                or ("Gpu" in needs and not ({"Frames", "Fullscreen"} <= needs))
                or ("Audio" in needs and not ({"Frames", "Input"} <= needs))
                or ("Surface" in needs and not ({"Frames", "Fullscreen", "Arena"} <= needs))
                or (needs & {"Backlight", "MultiTouch"} and "Input" not in needs)):
            sys.exit(f"Invalid service grants for {name}")


def check_needs(apps):
    # Ask Blood for the typed update signature, independent of formatting in main.blood.
    keys = [f'{a["name"]}/main.blood:update' for a in apps]
    result = subprocess.check_output(["blood", "--json", "show", "--sig", *keys], cwd="apps")
    report = json.loads(result)
    signatures = ({item["file"]: item["text"] for item in report["items"]}
                  if "items" in report else {keys[0].split(":")[0]: report["text"]})
    for app in apps:
        name = app["name"]
        match = re.search(r"\bneeds\s*\{([^}]*)\}", signatures[f"{name}/main.blood"])
        if not match or {s.strip() for s in match[1].split(",")} != set(app["needs"]):
            sys.exit(f"{name} update needs do not match declared services")


def icon_rows(path):
    pixels = path.read_text().splitlines()
    if len(pixels) != 11 or not all(re.fullmatch("[.#]{11}", row) for row in pixels):
        sys.exit(f"Expected an 11 by 11 icon in {path}")
    return [int(row.replace(".", "0").replace("#", "1"), 2) for row in pixels]


def standalone(name, apps):
    folder = Path("apps") / name
    manifest = folder / "app.json"
    if not manifest.is_file():
        sys.exit(f"No standalone manifest at {manifest}")
    app = json.loads(manifest.read_text())
    keys = set(app)
    if not {"label", "tag", "needs"} <= keys or keys - {"label", "tag", "needs", "arena_mib", "opt", "arena_slice"} or not isinstance(app["needs"], list):
        sys.exit(f"Expected label, tag, needs and optional arena_mib/opt/arena_slice in {manifest}")
    arena_mib = app.get("arena_mib", 0)
    if not isinstance(arena_mib, int) or isinstance(arena_mib, bool) or not 0 <= arena_mib <= 82:
        sys.exit(f"Invalid arena_mib in {manifest}")
    opt = app.get("opt", "Oz")
    if opt not in ("Oz", "O2"):
        sys.exit(f"Invalid opt in {manifest}")
    arena_slice = app.get("arena_slice", False)
    if not isinstance(arena_slice, bool):
        sys.exit(f"Invalid arena_slice in {manifest}")
    if (arena_mib or arena_slice) and "Arena" not in app["needs"]:
        sys.exit(f"arena_mib/arena_slice requires Arena grant in {manifest}")
    app.update(name=name, route="grid", entry=f"{name}_main", arena_mib=arena_mib, opt=opt, arena_slice=arena_slice)
    validate([app])
    if (not app["tag"] or app["tag"] in {a["tag"] for a in apps}
            or not re.fullmatch("[A-Z0-9][A-Z0-9 ]{0,9}", app["label"])):
        sys.exit(f"Invalid label or reserved tag in {manifest}")
    return app


def package(app, image):
    check_needs([app])
    rows = icon_rows(Path("apps") / app["name"] / "icon.txt")
    if not any(rows):
        sys.exit("An installed app needs a visible icon")
    data = bytearray(image)
    data.extend(struct.pack("<12s11I", app["label"].ljust(12).encode("ascii"), *rows))
    if len(data) > APP_BYTES:
        sys.exit(f"App and Home artwork exceed {APP_BYTES} bytes")
    grants = sum(1 << SERVICES.index(service) for service in app["needs"])
    grants |= app.get("arena_mib", 0) << 16
    struct.pack_into("<4s", data, 0, b"BPA2")
    struct.pack_into("<I", data, 12, len(data))
    struct.pack_into("<I", data, 28, grants)
    return data


def launcher(apps, home):
    # Shell destinations and app slots share one ordered list of hit targets.
    actions = {"deck": "DECK", "files": "FILES | APP_ACT"}
    for app in apps:
        route = app["route"]
        if route == "deck.panel":
            continue  # Only a live, host-configured tile can open this panel.
        actions[app["name"]] = ("DECK | APP_ACT | (SHOW_STATS << 24)" if route == "deck.stats"
                                else f'app_spec({app["name"].upper()}_APP).screen')
    targets = [tile["target"] for tile in home]
    if not 1 <= len(home) <= 6 or len(set(targets)) != len(home):
        sys.exit("Home needs one to six unique tiles")
    rows = [f"priv const HOME_COUNT: u32 = {len(home)}", "",
            "priv fn home_action(tile: u32) -> u32 {", "    match tile {"]
    art = ["priv fn home_art(mut frame: [u32], tile: u32, held: bool) {", "    match tile {"]
    for index, tile in enumerate(home, 1):
        name, label, icon = tile["target"], tile["label"], tile["icon"]
        if (name not in actions or not re.fullmatch("[A-Z0-9][A-Z0-9 ]{0,9}", label)
                or not re.fullmatch("[a-z][a-z0-9_]*", icon)):
            sys.exit(f"Invalid Home tile {index}")
        bits = icon_rows(Path(f"apps/icons/{icon}.txt"))
        rows.append(f"        {index} => {actions[name]},")
        art.extend([f'        {index} => draw_tile(mut frame, tile, held, b"{label:<10}",',
                    f'            [{", ".join(map(str, bits))}]),'])
    rows.extend(["        _ => 0,", "    }", "}", ""])
    art.extend(["        _ => (),", "    }", "}", ""])
    return rows + art


def table(apps, home):
    rows = ["// Generated from apps/registry.json by make registry.",
            f"priv const APP_BYTES: u32 = {APP_BYTES}",
            f"priv const DATA_WORDS: u32 = {DATA_WORDS}",
            f"priv const INSTALL_LIMIT: u32 = {INSTALL_LIMIT}",
            f"priv const APP_COUNT: u32 = {len(apps)}"]
    for i, app in enumerate(apps, 1):
        rows.append(f'priv const {app["name"].upper()}_APP: u32 = {i}')
    rows.extend(["", "priv fn app_spec(slot: u32) -> AppSpec {", "    match slot {"])
    for app in apps:
        screen, view = ROUTES.get(app["route"], (f'{app["name"].upper()}_APP << 4', "0"))
        grants = " | ".join("USE_" + s.upper() for s in app["needs"])
        rows.extend([f'        {app["name"].upper()}_APP => AppSpec {{',
                     f"            tag: 0x{tag(app):08x}, screen: {screen}, view: {view},",
                     f"            grants: {grants},", "        },"])
    rows.extend(["        _ => AppSpec { tag: 0, screen: 0, view: 0, grants: 0 },", "    }", "}", ""])
    return "\n".join(rows + launcher(apps, home))


def main(command, *args):
    registry = json.loads(Path("apps/registry.json").read_text())
    apps = registry["apps"]
    validate(apps)
    if command == "names":
        print(*(app["name"] for app in apps))
    elif command in ("link", "pack", "opt"):
        name = args[0]
        bundled = next((a for a in apps if a["name"] == name), None)
        app = bundled or standalone(name, apps)
        if command == "opt":
            print(app.get("opt", "Oz"))
        elif command == "link":
            if app.get("arena_slice"):
                print(f'--defsym=app_main=app_arena_trampoline --defsym=arena_app_main={app["entry"]} '
                      f'--defsym=app_kind={tag(app)} --defsym=app_bytes={APP_BYTES} --defsym=user_words={DATA_WORDS}')
            else:
                print(f'--defsym=app_main={app["entry"]} --defsym=app_kind={tag(app)} '
                      f'--defsym=app_bytes={APP_BYTES} --defsym=user_words={DATA_WORDS}')
        else:
            image = Path(f"build/apps/{name}/image").read_bytes()
            if int.from_bytes(image[24:28], "little") != tag(app):
                sys.exit("App tag changed during build")
            Path(f"build/{name}.app").write_bytes(image if bundled else package(app, image))
    elif command == "bundle":
        # Offsets in words let the boot image carry only actual packages.
        Path("build/apps.ld").write_text(
            f"app_bytes = {APP_BYTES};\nuser_words = {DATA_WORDS};\n"
            f"override_words = {(len(apps) + INSTALL_LIMIT) * APP_BYTES // 4};\n")
        with Path("build/apps.bundle").open("wb") as out:
            offsets = []
            out.write(bytes(4 * len(apps)))
            for app in apps:
                data = Path(f'build/{app["name"]}.app').read_bytes()
                if (not 32 < len(data) <= APP_BYTES or len(data) % 4 or
                        struct.unpack_from("<4s7I", data) !=
                        (b"BPA1", 2, 0x08012000, len(data), 0x08012020, DATA_WORDS, tag(app), 0)):
                    sys.exit(f'Wrong image for {app["name"]}')
                offsets.append(out.tell() // 4)
                out.write(data)
            out.seek(0)
            out.write(struct.pack(f"<{len(apps)}I", *offsets))
    elif command == "generate":
        check_needs(apps)
        source = table(apps, registry["home"])
        if not TABLE.exists() or TABLE.read_text() != source:
            TABLE.write_text(source)
    else:
        sys.exit("Unknown registry command")


if __name__ == "__main__":
    main(*sys.argv[1:])
