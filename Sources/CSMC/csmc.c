#include "csmc.h"
#include <string.h>

size_t csmc_param_size(void) { return sizeof(CSMCParam); }

kern_return_t csmc_open(io_connect_t *outConn) {
    if (!outConn) return kIOReturnBadArgument;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return kIOReturnNotFound;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, outConn);
    IOObjectRelease(service);
    return kr;
}

kern_return_t csmc_close(io_connect_t conn) {
    return IOServiceClose(conn);
}

kern_return_t csmc_call(io_connect_t conn, const CSMCParam *input, CSMCParam *output) {
    size_t outSize = sizeof(CSMCParam);
    memset(output, 0, sizeof(CSMCParam));
    return IOConnectCallStructMethod(conn, CSMC_SELECTOR_HANDLE_YPC_EVENT,
                                     input, sizeof(CSMCParam), output, &outSize);
}
