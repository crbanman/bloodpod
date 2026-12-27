// The launcher hands off an already identified Linux usbfs descriptor.
// Never inherit the device in a job or run a job with elevated privileges.
#include <errno.h>
#include <fcntl.h>
#include <linux/usbdevice_fs.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include <unistd.h>

int32_t deck_transfer(int32_t fd, uint32_t request, uint32_t value, uint32_t index,
                      uint32_t *reply, size_t words) {
    if (words != 4 || geteuid() == 0 || fcntl(fd, F_SETFD, FD_CLOEXEC) < 0)
        return -2;
    struct usbdevfs_ctrltransfer packet = {
        .bRequestType = 0xc0, .bRequest = request, .wValue = value,
        .wIndex = index, .wLength = 16, .timeout = 1000, .data = reply,
    };
    int size = ioctl(fd, USBDEVFS_CONTROL, &packet);
    return size < 0 && errno == EPIPE ? -2 : size;
}
