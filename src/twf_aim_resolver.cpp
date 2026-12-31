#include "twf_aim_resolver_v1.h"

#include <algorithm>
#include <cmath>
#include <mutex>
#include <vector>

namespace
{
    constexpr double kPi = 3.14159265358979323846;
    constexpr double kRankEpsilon = 1e-7;
    std::mutex g_mutex;
    std::vector<TwfAimCandidateV1> g_candidates;

    auto sub(const TwfVec3V1& a, const TwfVec3V1& b) -> TwfVec3V1 { return {a.x - b.x, a.y - b.y, a.z - b.z}; }
    auto mul(const TwfVec3V1& a, double s) -> TwfVec3V1 { return {a.x * s, a.y * s, a.z * s}; }
    auto dot(const TwfVec3V1& a, const TwfVec3V1& b) -> double { return a.x * b.x + a.y * b.y + a.z * b.z; }
    auto length(const TwfVec3V1& a) -> double { return std::sqrt(dot(a, a)); }
    auto normalize(const TwfVec3V1& a) -> TwfVec3V1
    {
        const double l = length(a);
        return l > 1e-9 ? mul(a, 1.0 / l) : TwfVec3V1{0, 0, 0};
    }
    auto finite(const TwfVec3V1& a) -> bool { return std::isfinite(a.x) && std::isfinite(a.y) && std::isfinite(a.z); }
    auto finite_number(double v) -> bool { return std::isfinite(v); }

    auto cone_intersects_sphere(const TwfVec3V1& forward, const TwfVec3V1& offset, double radius, double half_angle, double max_distance) -> bool
    {
        const auto f = normalize(forward);
        if (length(f) <= 0.5 || !finite(offset) || !finite_number(radius) || !finite_number(half_angle) || !finite_number(max_distance)) return false;
        if (half_angle <= 0.0 || half_angle >= kPi * 0.5 || max_distance <= 0.0) return false;
        radius = std::max(0.0, radius);
        const double axial = dot(offset, f);
        const double radial_distance = length(offset);
        if (axial <= radius || axial - radius > max_distance) return false;
        if (radial_distance <= radius) return true;
        const double angle = std::acos(std::clamp(axial / radial_distance, -1.0, 1.0));
        const double silhouette = std::asin(std::min(1.0, radius / radial_distance));
        return angle <= half_angle + silhouette;
    }

    auto within_circular_cone(const TwfVec3V1& direction, const TwfVec3V1& forward, double half_angle) -> bool
    {
        const auto d = normalize(direction);
        const auto f = normalize(forward);
        if (length(d) <= 0.5 || length(f) <= 0.5) return false;
        return std::acos(std::clamp(dot(d, f), -1.0, 1.0)) <= half_angle + 1e-9;
    }

    auto within_slot(const TwfAimSlotRequestV1& r, const TwfVec3V1& direction) -> bool
    {
        const auto d = normalize(direction);
        const auto f = normalize(r.neutral_forward);
        if (length(d) <= 0.5 || length(f) <= 0.5) return false;
        if (r.slot_max_yaw_degrees > 0.0 && r.slot_max_pitch_degrees > 0.0)
        {
            const auto right = normalize(r.neutral_right);
            const auto up = normalize(r.neutral_up);
            if (length(right) <= 0.5 || length(up) <= 0.5) return false;
            const double facing = dot(d, f);
            if (facing <= 0.0) return false;
            const double right_dot = dot(d, right);
            const double yaw = std::atan2(right_dot, facing) * 180.0 / kPi;
            const double pitch = std::atan2(dot(d, up), std::sqrt(std::max(0.0, facing * facing + right_dot * right_dot))) * 180.0 / kPi;
            return std::fabs(yaw) <= r.slot_max_yaw_degrees + 1e-4 && std::fabs(pitch) <= r.slot_max_pitch_degrees + 1e-4;
        }
        return r.slot_cone_half_angle_radians > 0.0 && within_circular_cone(d, f, r.slot_cone_half_angle_radians);
    }

    auto rank_less(const TwfAimCandidateV1& a, const TwfAimCandidateV1& b) -> bool
    {
        const bool a_size = (a.flags & TWF_AIM_CAND_SIZE_KNOWN) != 0;
        const bool b_size = (b.flags & TWF_AIM_CAND_SIZE_KNOWN) != 0;
        if (a_size != b_size) return a_size;
        if (a_size && std::fabs(a.radius - b.radius) > kRankEpsilon) return a.radius > b.radius;
        if (!a_size && std::fabs(a.max_health - b.max_health) > kRankEpsilon) return a.max_health > b.max_health;
        if (std::fabs(a.angle - b.angle) > kRankEpsilon) return a.angle < b.angle;
        if (std::fabs(a.distance - b.distance) > kRankEpsilon) return a.distance < b.distance;
        return a.target_token < b.target_token;
    }
}

extern "C"
{
    TWF_AIM_API uint32_t TWF_AIM_CALL TwfAimResolverAbiVersionV1(void)
    {
        return TWF_AIM_RESOLVER_ABI_VERSION;
    }

    TWF_AIM_API int32_t TWF_AIM_CALL TwfAimResolverClearV1(void)
    {
        try
        {
            std::lock_guard<std::mutex> lock(g_mutex);
            g_candidates.clear();
            return 0;
        }
        catch (...)
        {
            return -1;
        }
    }

    TWF_AIM_API int32_t TWF_AIM_CALL TwfAimResolverSubmitCandidateV1(const TwfAimCandidateV1* candidate)
    {
        try
        {
            if (!candidate || candidate->struct_size != sizeof(TwfAimCandidateV1)) return -1;
            if (!finite(candidate->center) || !finite(candidate->velocity)) return -2;
            if (!finite_number(candidate->radius) || !finite_number(candidate->max_health) || candidate->radius < 0.0) return -3;
            std::lock_guard<std::mutex> lock(g_mutex);
            if (g_candidates.size() >= 512) return -4;
            g_candidates.push_back(*candidate);
            return 0;
        }
        catch (...)
        {
            return -5;
        }
    }

    TWF_AIM_API int32_t TWF_AIM_CALL TwfAimResolverResolveSlotV1(const TwfAimSlotRequestV1* request, TwfAimSolutionV1* out_solution)
    {
        try
        {
            if (!request || !out_solution || request->struct_size != sizeof(TwfAimSlotRequestV1)
                || request->abi_version != TWF_AIM_RESOLVER_ABI_VERSION
                || out_solution->struct_size != sizeof(TwfAimSolutionV1)) return TWF_AIM_INVALID;
            *out_solution = TwfAimSolutionV1{};
            out_solution->struct_size = sizeof(TwfAimSolutionV1);
            if (!finite(request->camera_origin) || !finite(request->camera_forward) || !finite(request->muzzle)
                || !finite(request->neutral_forward) || length(request->camera_forward) <= 1e-9
                || length(request->neutral_forward) <= 1e-9) return TWF_AIM_INVALID;

            const TwfVec3V1 camera_forward = normalize(request->camera_forward);
            std::vector<TwfAimCandidateV1> ranked;
            {
                std::lock_guard<std::mutex> lock(g_mutex);
                ranked.reserve(g_candidates.size());
                for (auto candidate : g_candidates)
                {
                    if ((candidate.flags & (TWF_AIM_CAND_VISIBLE | TWF_AIM_CAND_ALIVE)) != (TWF_AIM_CAND_VISIBLE | TWF_AIM_CAND_ALIVE)) continue;
                    const TwfVec3V1 offset = sub(candidate.center, request->camera_origin);
                    const double distance = length(offset);
                    if (distance <= 1e-6) continue;
                    const double cosine = std::clamp(dot(offset, camera_forward) / distance, -1.0, 1.0);
                    const double angle = std::acos(cosine);
                    if (!cone_intersects_sphere(camera_forward, offset, candidate.radius,
                        request->reticle_half_angle_radians, request->max_distance_cm)) continue;
                    candidate.distance = distance;
                    candidate.angle = angle;
                    ranked.push_back(candidate);
                }
            }
            std::sort(ranked.begin(), ranked.end(), rank_less);
            for (uint32_t rank = 0; rank < static_cast<uint32_t>(ranked.size()); ++rank)
            {
                const auto& candidate = ranked[rank];
                const TwfVec3V1 direction = normalize(sub(candidate.center, request->muzzle));
                if (length(direction) <= 0.5 || !within_slot(*request, direction)) continue;
                out_solution->status = TWF_AIM_OK;
                out_solution->target_token = candidate.target_token;
                out_solution->rank = rank + 1;
                out_solution->direction = direction;
                out_solution->target_center = candidate.center;
                out_solution->target_velocity = candidate.velocity;
                out_solution->target_radius = candidate.radius;
                out_solution->target_max_health = candidate.max_health;
                return TWF_AIM_OK;
            }
            out_solution->status = TWF_AIM_NO_TARGET;
            return TWF_AIM_NO_TARGET;
        }
        catch (...)
        {
            if (out_solution)
            {
                out_solution->status = TWF_AIM_INVALID;
                out_solution->target_token = 0;
                out_solution->rank = 0;
            }
            return TWF_AIM_INVALID;
        }
    }
}
