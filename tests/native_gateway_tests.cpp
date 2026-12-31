#include "twf_native_gateway_v1.h"

#include <cmath>
#include <cstdint>
#include <iostream>
#include <string>

namespace
{
    int failures = 0;
    void check(bool condition, const char* message)
    {
        if (!condition) { ++failures; std::cerr << "FAIL " << message << '\n'; }
    }

    struct BackendFixture
    {
        int invocations{};
        int shutdowns{};
        uint64_t last_request{};
        uint32_t last_op{};
    } fixture;

    int32_t TWF_GATEWAY_CALL invoke_fixture(void* user, const TwfGatewayRequestV1* request, TwfGatewayReceiptV1* receipt)
    {
        auto& f = *static_cast<BackendFixture*>(user);
        ++f.invocations;
        f.last_request = request->request_id;
        f.last_op = request->op;
        receipt->backend_handle = 4100 + request->request_id;
        if (request->op == TWF_GATEWAY_OP_CANCEL) return TWF_GATEWAY_REJECTED;
        return TWF_GATEWAY_OK;
    }

    void TWF_GATEWAY_CALL shutdown_fixture(void* user)
    {
        ++static_cast<BackendFixture*>(user)->shutdowns;
    }
}

int main()
{
    check(TwfGatewayAbiVersionV1() == TWF_GATEWAY_ABI_VERSION, "gateway ABI version");
    check(TwfGatewayPendingEventCountV1() == 0, "fresh event queue empty");

    TwfGatewayBackendDescriptorV1 descriptor{};
    descriptor.struct_size = sizeof(descriptor);
    descriptor.abi_version = TWF_GATEWAY_ABI_VERSION;
    descriptor.backend_id = "test.ballistic";
    descriptor.capability_flags = 0x3u;
    descriptor.max_active_carriers = 64;
    descriptor.invoke = invoke_fixture;
    descriptor.shutdown = shutdown_fixture;
    descriptor.user_data = &fixture;

    uint64_t token = 0;
    check(TwfGatewayRegisterBackendV1(&descriptor, &token) == TWF_GATEWAY_OK && token != 0, "backend registration");
    uint64_t duplicate = 0;
    check(TwfGatewayRegisterBackendV1(&descriptor, &duplicate) == TWF_GATEWAY_DUPLICATE_BACKEND && duplicate == 0,
        "duplicate backend id rejected");
    uint64_t found = 0;
    check(TwfGatewayFindBackendByIdV1("test.ballistic", &found) == TWF_GATEWAY_OK && found == token,
        "backend lookup by stable id");
    check(TwfGatewayFindBackendByIdV1("test.missing", &found) == TWF_GATEWAY_NOT_FOUND && found == 0,
        "unknown backend id rejected");
    char backend_id[64]{};
    check(TwfGatewayGetBackendIdV1(token, backend_id, sizeof(backend_id)) == TWF_GATEWAY_OK
        && std::string(backend_id) == "test.ballistic", "event routing reverse lookup by token");
    char too_small[3]{};
    check(TwfGatewayGetBackendIdV1(token, too_small, sizeof(too_small)) == TWF_GATEWAY_INVALID_ARGUMENT,
        "backend id buffer bounds checked");

    TwfGatewayBackendDescriptorV1 wrong_abi = descriptor;
    wrong_abi.backend_id = "test.wrong";
    wrong_abi.abi_version = 999;
    check(TwfGatewayRegisterBackendV1(&wrong_abi, &duplicate) == TWF_GATEWAY_ABI_MISMATCH, "ABI mismatch rejected");

    uint8_t launch_payload[4] = {1, 2, 3, 4};
    TwfGatewayRequestV1 request{};
    request.struct_size = sizeof(request);
    request.abi_version = TWF_GATEWAY_ABI_VERSION;
    request.request_id = 73;
    request.backend_token = token;
    request.op = TWF_GATEWAY_OP_LAUNCH;
    request.provider_id = "author.test:bullet";
    request.payload = launch_payload;
    request.payload_size = sizeof(launch_payload);
    TwfGatewayReceiptV1 receipt{};
    receipt.struct_size = sizeof(receipt);
    const int32_t result = TwfGatewayInvokeV1(&request, &receipt);
    check(result == TWF_GATEWAY_OK && receipt.status == TWF_GATEWAY_OK, "successful synchronous receipt");
    check(receipt.request_id == 73 && receipt.backend_token == token && receipt.backend_handle == 4173,
        "receipt echoes request/backend identity and backend handle");
    check(fixture.invocations == 1 && fixture.last_request == 73 && fixture.last_op == TWF_GATEWAY_OP_LAUNCH,
        "request routed to registered backend exactly once");

    request.op = TWF_GATEWAY_OP_CANCEL;
    check(TwfGatewayInvokeV1(&request, &receipt) == TWF_GATEWAY_REJECTED && receipt.request_id == 73,
        "backend rejection remains correlated with request");

    const uint8_t event_payload[4] = {9, 8, 7, 6};
    check(TwfGatewayPublishEventV1(token, TWF_GATEWAY_EVENT_BACKEND_EVENT, 27, 73, 4173,
        event_payload, sizeof(event_payload)) == TWF_GATEWAY_OK, "backend publishes owned event payload");
    check(TwfGatewayPendingEventCountV1() == 1, "event queued");
    TwfGatewayEventV1 event{};
    event.struct_size = sizeof(event);
    check(TwfGatewayPollEventV1(&event) == TWF_GATEWAY_OK, "event polled on gateway entry thread");
    check(event.type == TWF_GATEWAY_EVENT_BACKEND_EVENT && event.event_code == 27 && event.request_id == 73
        && event.backend_handle == 4173 && event.backend_token == token && event.sequence == 1
        && event.payload_size == 4 && event.payload && event.payload[0] == 9 && event.payload[3] == 6,
        "event carries backend/request/handle correlation and copied payload");
    check(TwfGatewayPollEventV1(&event) == TWF_GATEWAY_NOT_AVAILABLE, "queue empty after poll");

    check(TwfGatewayPublishEventV1(token, TWF_GATEWAY_EVENT_TERMINAL, 99, 74, 4174, nullptr, 0) == TWF_GATEWAY_OK,
        "terminal event without payload accepted");
    check(TwfGatewayUnregisterBackendV1(token) == TWF_GATEWAY_OK && fixture.shutdowns == 1,
        "unregister calls backend shutdown");
    check(TwfGatewayPendingEventCountV1() == 0, "unregister removes backend stale events");
    check(TwfGatewayInvokeV1(&request, &receipt) == TWF_GATEWAY_NOT_FOUND, "unregistered backend cannot receive requests");
    check(TwfGatewayUnregisterBackendV1(token) == TWF_GATEWAY_NOT_FOUND, "double unregister rejected");

    if (failures == 0) std::cout << "PASS native gateway: registration, ABI checks, synchronous echo, rejection, owned event queue and unregister cleanup\n";
    return failures == 0 ? 0 : 1;
}
