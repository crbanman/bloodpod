# Inspect the configured DFU target just before USB enumeration.
source tests/n72.gdb
thbreak *relocate_code
continue
# U-Boot relocates itself before running the default boot command.
set $offset = $r0 - (unsigned int)&_start
set $usb = (unsigned int)&run_usb_dnl_gadget + $offset
define check_dfu
    if $pc != $usb || $r0 != 0 || !$_streq((char*)$r1, "usb_dnl_dfu")
        echo Expected the USB DFU fallback\n
        quit 1
    end
    set $list = (struct list_head*)((unsigned int)&dfu_list + $offset)
    set $alt = (struct dfu_entity*)((char*)$list->next - (unsigned int)&((struct dfu_entity*)0)->list)
    if $alt->list.next != $list || $alt->alt != 0 || $alt->dev_type != DFU_DEV_RAM || $alt->layout != DFU_RAM_ADDR
        echo Expected exactly one RAM download target\n
        quit 1
    end
    if $alt->data.ram.start != 0x09000000 || $alt->data.ram.size != 0x01000000
        echo Unexpected DFU staging window\n
        quit 1
    end
    echo USB DFU fallback configured for 16 MiB of RAM\n
end
thbreak *$usb
continue
check_dfu
