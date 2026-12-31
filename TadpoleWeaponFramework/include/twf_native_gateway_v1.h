#pragma once

#include <stdint.h>

#ifdef _WIN32
#define TWF_GATEWAY_CALL __cdecl
#ifdef TWF_GATEWAY_BUILD
#define TWF_GATEWAY_API __declspec(dllexport)
#else
#define TWF_GATEWAY_API __declspec(dllimport)
#endif
#else
#define TWF_GATEWAY_CALL
#define TWF_GATEWAY_API
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define TWF_GATEWAY_ABI_VERSION 1u
#define TWF_GATEWAY_BACKEND_ID_MAX 32u
#define TWF_GATEWAY_DETAIL_MAX 96u
#define TWF_GATEWAY_EVENT_PAYLOAD_MAX 65536u

typedef enum TwfGatewayStatusV1 {
    TWF_GATEWAY_OK = 0,
    TWF_GATEWAY_NOT_AVAILABLE = 1,
    TWF_GATEWAY_NOT_FOUND = 2,
    TWF_GATEWAY_DUPLICATE_BACKEND = 3,
    TWF_GATEWAY_INVALID_ARGUMENT = 4,
    TWF_GATEWAY_ABI_MISMATCH = 5,
    TWF_GATEWAY_UNSUPPORTED_OP = 6,
    TWF_GATEWAY_REJECTED = 7,
    TWF_GATEWAY_QUEUE_FULL = 8,
    TWF_GATEWAY_INTERNAL_ERROR = 9
} TwfGatewayStatusV1;

/* Generic operations. Values >= 0x10000 are backend-specific. */
typedef enum TwfGatewayOpV1 {
    TWF_GATEWAY_OP_QUERY = 1,
    TWF_GATEWAY_OP_LAUNCH = 2,
    TWF_GATEWAY_OP_START_CONTINUOUS = 3,
    TWF_GATEWAY_OP_LAUNCH_GUIDED = 4,
    TWF_GATEWAY_OP_STOP = 5,
    TWF_GATEWAY_OP_CANCEL = 6
} TwfGatewayOpV1;

typedef enum TwfGatewayEventTypeV1 {
    TWF_GATEWAY_EVENT_BACKEND_EVENT = 1,
    TWF_GATEWAY_EVENT_TERMINAL = 2
} TwfGatewayEventTypeV1;

enum TwfGatewayCapabilityV1 {
    TWF_GATEWAY_CAP_LAUNCH = 1u << 0,
    TWF_GATEWAY_CAP_START_CONTINUOUS = 1u << 1,
    TWF_GATEWAY_CAP_GUIDED = 1u << 2,
    TWF_GATEWAY_CAP_STOP = 1u << 3,
    TWF_GATEWAY_CAP_BACKEND_EVENTS = 1u << 4
};

typedef struct TwfGatewayRequestV1 {
    uint32_t struct_size;
    uint32_t abi_version;
    uint64_t request_id;
    uint64_t backend_token;
    uint32_t op;
    uint32_t flags;
    const char* provider_id;
    const uint8_t* payload;
    uint32_t payload_size;
    uint32_t reserved;
} TwfGatewayRequestV1;

typedef struct TwfGatewayReceiptV1 {
    uint32_t struct_size;
    uint32_t status;
    uint64_t request_id;
    uint64_t backend_token;
    uint64_t backend_handle;
    char detail[TWF_GATEWAY_DETAIL_MAX];
} TwfGatewayReceiptV1;

typedef struct TwfGatewayEventV1 {
    uint32_t struct_size;
    uint32_t type;
    uint32_t event_code;
    uint32_t payload_size;
    uint64_t sequence;
    uint64_t request_id;
    uint64_t backend_token;
    uint64_t backend_handle;
    const uint8_t* payload;
} TwfGatewayEventV1;

/* The callback executes only on the GameThread calling TwfGatewayInvokeV1. */
typedef int32_t (TWF_GATEWAY_CALL *TwfGatewayInvokeFnV1)(void* user_data,
    const TwfGatewayRequestV1* request, TwfGatewayReceiptV1* receipt);
typedef void (TWF_GATEWAY_CALL *TwfGatewayShutdownFnV1)(void* user_data);

typedef struct TwfGatewayBackendDescriptorV1 {
    uint32_t struct_size;
    uint32_t abi_version;
    const char* backend_id;
    uint32_t capability_flags;
    uint32_t max_active_carriers;
    TwfGatewayInvokeFnV1 invoke;
    TwfGatewayShutdownFnV1 shutdown;
    void* user_data;
} TwfGatewayBackendDescriptorV1;

TWF_GATEWAY_API uint32_t TWF_GATEWAY_CALL TwfGatewayAbiVersionV1(void);
TWF_GATEWAY_API int32_t TWF_GATEWAY_CALL TwfGatewayFindBackendByIdV1(
    const char* backend_id, uint64_t* out_backend_token);
TWF_GATEWAY_API int32_t TWF_GATEWAY_CALL TwfGatewayGetBackendIdV1(
    uint64_t backend_token, char* out_backend_id, uint32_t out_capacity);
TWF_GATEWAY_API int32_t TWF_GATEWAY_CALL TwfGatewayRegisterBackendV1(
    const TwfGatewayBackendDescriptorV1* descriptor, uint64_t* out_backend_token);
TWF_GATEWAY_API int32_t TWF_GATEWAY_CALL TwfGatewayUnregisterBackendV1(uint64_t backend_token);
TWF_GATEWAY_API int32_t TWF_GATEWAY_CALL TwfGatewayInvokeV1(
    const TwfGatewayRequestV1* request, TwfGatewayReceiptV1* out_receipt);
TWF_GATEWAY_API int32_t TWF_GATEWAY_CALL TwfGatewayPublishEventV1(uint64_t backend_token,
    uint32_t type, uint32_t event_code, uint64_t request_id, uint64_t backend_handle,
    const uint8_t* payload, uint32_t payload_size);
/* payload pointer remains valid until the next poll/drain/register call. */
TWF_GATEWAY_API int32_t TWF_GATEWAY_CALL TwfGatewayPollEventV1(TwfGatewayEventV1* out_event);
TWF_GATEWAY_API uint32_t TWF_GATEWAY_CALL TwfGatewayPendingEventCountV1(void);

#ifdef __cplusplus
}
#endif
