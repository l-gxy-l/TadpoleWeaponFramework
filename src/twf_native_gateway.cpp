#include "twf_native_gateway_v1.h"

#include <algorithm>
#include <atomic>
#include <cstring>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

namespace
{
    struct Backend
    {
        uint64_t token{};
        std::string id{};
        uint32_t capabilities{};
        uint32_t max_active{};
        TwfGatewayInvokeFnV1 invoke{};
        TwfGatewayShutdownFnV1 shutdown{};
        void* user_data{};
    };

    struct QueuedEvent
    {
        uint64_t sequence{};
        uint64_t backend_token{};
        uint32_t type{};
        uint32_t event_code{};
        uint64_t request_id{};
        uint64_t backend_handle{};
        std::vector<uint8_t> payload;
    };

    constexpr size_t kEventCapacity = 512;

    struct GatewayState
    {
        std::mutex registry_mutex;
        std::unordered_map<uint64_t, std::shared_ptr<Backend>> backends;
        std::atomic<uint64_t> next_token{1};
        std::mutex event_mutex;
        std::deque<QueuedEvent> events;
        std::atomic<uint64_t> next_sequence{1};
        std::vector<uint8_t> last_payload;
    };

    auto state() -> GatewayState&
    {
        static GatewayState instance;
        return instance;
    }

    auto bounded_copy(char* destination, size_t capacity, const char* source) -> void
    {
        if (!destination || capacity == 0) return;
        if (!source) source = "";
        const size_t length = (std::min)(capacity - 1, std::strlen(source));
        std::memcpy(destination, source, length);
        destination[length] = '\0';
    }

    auto find_backend(uint64_t token) -> std::shared_ptr<Backend>
    {
        auto& s = state();
        std::lock_guard lock(s.registry_mutex);
        const auto it = s.backends.find(token);
        return it == s.backends.end() ? nullptr : it->second;
    }
}

extern "C"
{
    uint32_t TWF_GATEWAY_CALL TwfGatewayAbiVersionV1(void) { return TWF_GATEWAY_ABI_VERSION; }

    int32_t TWF_GATEWAY_CALL TwfGatewayFindBackendByIdV1(const char* backend_id, uint64_t* out_backend_token)
    {
        if (!backend_id || !backend_id[0] || !out_backend_token) return TWF_GATEWAY_INVALID_ARGUMENT;
        *out_backend_token = 0;
        auto& s = state();
        std::lock_guard lock(s.registry_mutex);
        for (const auto& [token, backend] : s.backends)
        {
            if (backend && backend->id == backend_id)
            {
                *out_backend_token = token;
                return TWF_GATEWAY_OK;
            }
        }
        return TWF_GATEWAY_NOT_FOUND;
    }

    int32_t TWF_GATEWAY_CALL TwfGatewayGetBackendIdV1(uint64_t backend_token, char* out_backend_id, uint32_t out_capacity)
    {
        if (backend_token == 0 || !out_backend_id || out_capacity == 0) return TWF_GATEWAY_INVALID_ARGUMENT;
        out_backend_id[0] = '\0';
        const auto backend = find_backend(backend_token);
        if (!backend) return TWF_GATEWAY_NOT_FOUND;
        if (backend->id.size() + 1 > out_capacity) return TWF_GATEWAY_INVALID_ARGUMENT;
        bounded_copy(out_backend_id, out_capacity, backend->id.c_str());
        return TWF_GATEWAY_OK;
    }

    int32_t TWF_GATEWAY_CALL TwfGatewayRegisterBackendV1(const TwfGatewayBackendDescriptorV1* descriptor, uint64_t* out_backend_token)
    {
        if (!descriptor || !out_backend_token) return TWF_GATEWAY_INVALID_ARGUMENT;
        *out_backend_token = 0;
        if (descriptor->abi_version != TWF_GATEWAY_ABI_VERSION) return TWF_GATEWAY_ABI_MISMATCH;
        if (descriptor->struct_size < sizeof(TwfGatewayBackendDescriptorV1)) return TWF_GATEWAY_ABI_MISMATCH;
        if (!descriptor->backend_id || !descriptor->backend_id[0] || !descriptor->invoke) return TWF_GATEWAY_INVALID_ARGUMENT;
        const size_t id_length = std::strlen(descriptor->backend_id);
        if (id_length == 0 || id_length >= TWF_GATEWAY_BACKEND_ID_MAX) return TWF_GATEWAY_INVALID_ARGUMENT;

        auto& s = state();
        std::lock_guard lock(s.registry_mutex);
        for (const auto& [token, existing] : s.backends)
        {
            (void)token;
            if (existing && existing->id == descriptor->backend_id) return TWF_GATEWAY_DUPLICATE_BACKEND;
        }
        const uint64_t token = s.next_token.fetch_add(1, std::memory_order_relaxed);
        auto backend = std::make_shared<Backend>();
        backend->token = token;
        backend->id = descriptor->backend_id;
        backend->capabilities = descriptor->capability_flags;
        backend->max_active = descriptor->max_active_carriers;
        backend->invoke = descriptor->invoke;
        backend->shutdown = descriptor->shutdown;
        backend->user_data = descriptor->user_data;
        s.backends.emplace(token, std::move(backend));
        *out_backend_token = token;
        return TWF_GATEWAY_OK;
    }

    int32_t TWF_GATEWAY_CALL TwfGatewayUnregisterBackendV1(uint64_t backend_token)
    {
        if (backend_token == 0) return TWF_GATEWAY_INVALID_ARGUMENT;
        std::shared_ptr<Backend> removed;
        {
            auto& s = state();
            std::lock_guard lock(s.registry_mutex);
            const auto it = s.backends.find(backend_token);
            if (it == s.backends.end()) return TWF_GATEWAY_NOT_FOUND;
            removed = std::move(it->second);
            s.backends.erase(it);
        }
        if (removed && removed->shutdown)
        {
            try { removed->shutdown(removed->user_data); }
            catch (...) { return TWF_GATEWAY_INTERNAL_ERROR; }
        }
        auto& s = state();
        std::lock_guard event_lock(s.event_mutex);
        for (auto it = s.events.begin(); it != s.events.end();)
            it = it->backend_token == backend_token ? s.events.erase(it) : std::next(it);
        return TWF_GATEWAY_OK;
    }

    int32_t TWF_GATEWAY_CALL TwfGatewayInvokeV1(const TwfGatewayRequestV1* request, TwfGatewayReceiptV1* out_receipt)
    {
        if (!request || !out_receipt) return TWF_GATEWAY_INVALID_ARGUMENT;
        const uint32_t receipt_size = out_receipt->struct_size;
        std::memset(out_receipt, 0, sizeof(*out_receipt));
        out_receipt->struct_size = receipt_size ? receipt_size : sizeof(*out_receipt);
        out_receipt->request_id = request->request_id;
        out_receipt->backend_token = request->backend_token;
        if (request->abi_version != TWF_GATEWAY_ABI_VERSION || request->struct_size < sizeof(TwfGatewayRequestV1)
            || receipt_size < sizeof(TwfGatewayReceiptV1) && receipt_size != 0)
            return out_receipt->status = TWF_GATEWAY_ABI_MISMATCH;
        if (request->backend_token == 0 || request->op == 0 || (request->payload_size > 0 && !request->payload))
            return out_receipt->status = TWF_GATEWAY_INVALID_ARGUMENT;
        const auto backend = find_backend(request->backend_token);
        if (!backend || !backend->invoke) return out_receipt->status = TWF_GATEWAY_NOT_FOUND;

        TwfGatewayReceiptV1 receipt{};
        receipt.struct_size = sizeof(receipt);
        receipt.request_id = request->request_id;
        receipt.backend_token = request->backend_token;
        receipt.status = TWF_GATEWAY_NOT_AVAILABLE;
        int32_t result = TWF_GATEWAY_INTERNAL_ERROR;
        try { result = backend->invoke(backend->user_data, request, &receipt); }
        catch (...) { result = TWF_GATEWAY_INTERNAL_ERROR; }
        receipt.struct_size = sizeof(receipt);
        receipt.request_id = request->request_id;
        receipt.backend_token = request->backend_token;
        receipt.status = static_cast<uint32_t>(result);
        receipt.detail[TWF_GATEWAY_DETAIL_MAX - 1] = '\0';
        std::memcpy(out_receipt, &receipt, (std::min)(static_cast<size_t>(receipt_size ? receipt_size : sizeof(receipt)), sizeof(receipt)));
        return result;
    }

    int32_t TWF_GATEWAY_CALL TwfGatewayPublishEventV1(uint64_t backend_token, uint32_t type, uint32_t event_code,
        uint64_t request_id, uint64_t backend_handle, const uint8_t* payload, uint32_t payload_size)
    {
        if (backend_token == 0 || type == 0) return TWF_GATEWAY_INVALID_ARGUMENT;
        if (payload_size > TWF_GATEWAY_EVENT_PAYLOAD_MAX || (payload_size > 0 && !payload)) return TWF_GATEWAY_INVALID_ARGUMENT;
        if (!find_backend(backend_token)) return TWF_GATEWAY_NOT_FOUND;
        auto& s = state();
        std::lock_guard lock(s.event_mutex);
        if (s.events.size() >= kEventCapacity) return TWF_GATEWAY_QUEUE_FULL;
        QueuedEvent event;
        event.sequence = s.next_sequence.fetch_add(1, std::memory_order_relaxed);
        event.backend_token = backend_token;
        event.type = type;
        event.event_code = event_code;
        event.request_id = request_id;
        event.backend_handle = backend_handle;
        if (payload_size > 0) event.payload.assign(payload, payload + payload_size);
        s.events.emplace_back(std::move(event));
        return TWF_GATEWAY_OK;
    }

    int32_t TWF_GATEWAY_CALL TwfGatewayPollEventV1(TwfGatewayEventV1* out_event)
    {
        if (!out_event) return TWF_GATEWAY_INVALID_ARGUMENT;
        const uint32_t caller_size = out_event->struct_size;
        std::memset(out_event, 0, sizeof(*out_event));
        out_event->struct_size = caller_size ? caller_size : sizeof(*out_event);
        if (caller_size < sizeof(TwfGatewayEventV1) && caller_size != 0) return TWF_GATEWAY_ABI_MISMATCH;
        auto& s = state();
        std::lock_guard lock(s.event_mutex);
        if (s.events.empty()) return TWF_GATEWAY_NOT_AVAILABLE;
        QueuedEvent event = std::move(s.events.front());
        s.events.pop_front();
        s.last_payload = std::move(event.payload);
        out_event->struct_size = sizeof(TwfGatewayEventV1);
        out_event->type = event.type;
        out_event->event_code = event.event_code;
        out_event->payload_size = static_cast<uint32_t>(s.last_payload.size());
        out_event->sequence = event.sequence;
        out_event->request_id = event.request_id;
        out_event->backend_token = event.backend_token;
        out_event->backend_handle = event.backend_handle;
        out_event->payload = s.last_payload.empty() ? nullptr : s.last_payload.data();
        return TWF_GATEWAY_OK;
    }

    uint32_t TWF_GATEWAY_CALL TwfGatewayPendingEventCountV1(void)
    {
        auto& s = state();
        std::lock_guard lock(s.event_mutex);
        return static_cast<uint32_t>(s.events.size());
    }
}

