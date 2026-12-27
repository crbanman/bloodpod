"""Build the kernel slot table, link arguments and padded boot bundle in the same order."""
import json
from pathlib import Path
import re
import subprocess
import sys

ROUTES = {
    "home.console": ("CONSOLE", "0"),
    "home.system": ("SYSTEM", "0"),
    "deck.panel": ("DECK", "PANEL_VIEW"),
    "deck.stats": ("DECK", "CPU_VIEW"),
}
SERVICES = ("Display", "Input", "Timer", "Telemetry", "SystemInfo", "Backlight")
TABLE = Path("kernel/registry.blood")


def tag(app):
    return int.from_bytes(app["tag"].encode("ascii"), "little")


def validate(apps):
    for key in ("name", "entry", "tag", "route"):
        if len({a[key] for a in apps}) != len(apps):
            sys.exit(f"Duplicate app {key}")
    for app in apps:
        name, route, needs = app["name"], app["route"], set(app["needs"])
        if (not re.fullmatch("[a-z][a-z0-9_]*", name)
                or not re.fullmatch("[a-z][a-z0-9_]*_main", app["entry"])
                or not re.fullmatch("[A-Z0-9]{4}|", app["tag"]) or route not in ROUTES):
            sys.exit(f"Invalid app definition for {name}")
        if ("Display" not in needs or needs.difference(SERVICES) or len(needs) != len(app["needs"])
                or ("Telemetry" in needs) != route.startswith("deck.")
                or (needs & {"SystemInfo", "Backlight"} and route != "home.system")
                or ("Backlight" in needs and "Input" not in needs)):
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
            sys.exit(f"{name} update needs do not match apps/registry.json")


def table(apps):
    rows = ["// Generated from apps/registry.json by make registry.",
            f"priv const APP_COUNT: u32 = {len(apps)}"]
    for i, app in enumerate(apps, 1):
        rows.append(f'priv const {app["name"].upper()}_APP: u32 = {i}')
    rows.extend(["", "priv fn app_spec(slot: u32) -> AppSpec {", "    match slot {"])
    for app in apps:
        screen, view = ROUTES[app["route"]]
        grants = " | ".join("USE_" + s.upper() for s in app["needs"])
        rows.extend([f'        {app["name"].upper()}_APP => AppSpec {{',
                     f"            tag: 0x{tag(app):08x}, screen: {screen}, view: {view},",
                     f"            grants: {grants},", "        },"])
    rows.extend(["        _ => AppSpec { tag: 0, screen: 0, view: 0, grants: 0 },", "    }", "}", ""])
    return "\n".join(rows)


def main(command, *args):
    apps = json.loads(Path("apps/registry.json").read_text())
    validate(apps)
    if command == "names":
        print(*(app["name"] for app in apps))
    elif command == "link":
        app = next((a for a in apps if a["name"] == args[0]), None)
        if not app:
            sys.exit("Unknown app")
        print(f'--defsym=app_main={app["entry"]} --defsym=app_kind={tag(app)}')
    elif command == "bundle":
        with Path("build/apps.bundle").open("wb") as out:
            for app in apps:
                data = Path(f'build/{app["name"]}.app').read_bytes()
                if not 32 < len(data) <= 8192 or int.from_bytes(data[24:28], "little") != tag(app):
                    sys.exit(f'Wrong image for {app["name"]}')
                out.write(data.ljust(8192, b"\0"))
    elif command == "generate":
        check_needs(apps)
        source = table(apps)
        if not TABLE.exists() or TABLE.read_text() != source:
            TABLE.write_text(source)
    else:
        sys.exit("Unknown registry command")


if __name__ == "__main__":
    main(*sys.argv[1:])
