#ifndef CSMC_H
#define CSMC_H

#include <stdint.h>
#include <stdbool.h>
#include <IOKit/IOKitLib.h>

// AppleSMC user-client structures. The layout must match the kernel's SMCParamStruct
// exactly (80 bytes on arm64/x86_64). Do not reorder fields.

typedef struct {
    unsigned char major;
    unsigned char minor;
    unsigned char build;
    unsigned char reserved[1];
    uint16_t release;
} CSMCVersion;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} CSMCPLimitData;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t dataAttributes;
} CSMCKeyInfo;

typedef struct {
    uint32_t key;
    CSMCVersion vers;
    CSMCPLimitData pLimitData;
    CSMCKeyInfo keyInfo;
    uint8_t result;
    uint8_t status;
    uint8_t data8;
    uint32_t data32;
    uint8_t bytes[32];
} CSMCParam;

enum {
    CSMC_SELECTOR_HANDLE_YPC_EVENT = 2,
    CSMC_CMD_READ_BYTES = 5,
    CSMC_CMD_WRITE_BYTES = 6,
    CSMC_CMD_READ_INDEX = 8,
    CSMC_CMD_READ_KEYINFO = 9,
};

/// Size of CSMCParam (should be 80).
size_t csmc_param_size(void);

/// Opens a connection to AppleSMC. Returns KERN_SUCCESS and stores the connection.
kern_return_t csmc_open(io_connect_t *outConn);

/// Closes a connection.
kern_return_t csmc_close(io_connect_t conn);

/// Performs one SMC call (selector 2). `input` and `output` must point to CSMCParam.
kern_return_t csmc_call(io_connect_t conn, const CSMCParam *input, CSMCParam *output);

#endif
