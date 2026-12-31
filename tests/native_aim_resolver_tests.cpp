#include "twf_aim_resolver_v1.h"
#include <cmath>
#include <iostream>

namespace
{
    constexpr double kPi = 3.14159265358979323846;
    TwfAimSlotRequestV1 slot(double yaw_degrees, double pitch_degrees, double cone_degrees, TwfVec3V1 muzzle = {0, 0, 0})
    {
        TwfAimSlotRequestV1 r{};
        r.struct_size = sizeof(r);
        r.abi_version = TWF_AIM_RESOLVER_ABI_VERSION;
        r.slot_token = 1;
        r.camera_origin = {0, 0, 0};
        r.camera_forward = {1, 0, 0};
        r.muzzle = muzzle;
        r.neutral_forward = {1, 0, 0};
        r.neutral_right = {0, 1, 0};
        r.neutral_up = {0, 0, 1};
        r.reticle_half_angle_radians = 10.0 * kPi / 180.0;
        r.max_distance_cm = 12000.0;
        r.slot_max_yaw_degrees = yaw_degrees;
        r.slot_max_pitch_degrees = pitch_degrees;
        r.slot_cone_half_angle_radians = cone_degrees * kPi / 180.0;
        return r;
    }

    TwfAimCandidateV1 candidate(uint64_t token, TwfVec3V1 center, double radius, double max_health,
        uint32_t flags = TWF_AIM_CAND_VISIBLE | TWF_AIM_CAND_ALIVE | TWF_AIM_CAND_SIZE_KNOWN)
    {
        TwfAimCandidateV1 c{};
        c.struct_size = sizeof(c);
        c.flags = flags;
        c.target_token = token;
        c.center = center;
        c.velocity = {0, 100, 0};
        c.radius = radius;
        c.max_health = max_health;
        return c;
    }
}

int main()
{
    int fail = 0;
    auto check = [&](bool v, const char* m) { if (!v) { ++fail; std::cerr << "FAIL " << m << '\n'; } };
    check(TwfAimResolverAbiVersionV1() == TWF_AIM_RESOLVER_ABI_VERSION, "abi version");
    check(TwfAimResolverClearV1() == 0, "clear");

    const auto small = candidate(11, {1000, 100, 0}, 50, 5);
    const auto large = candidate(22, {1500, 300, 0}, 300, 1000);
    const auto dead = candidate(33, {1000, 0, 0}, 999, 9999, TWF_AIM_CAND_VISIBLE | TWF_AIM_CAND_SIZE_KNOWN);
    const auto hidden = candidate(44, {1000, 0, 0}, 999, 9999, TWF_AIM_CAND_ALIVE | TWF_AIM_CAND_SIZE_KNOWN);
    check(TwfAimResolverSubmitCandidateV1(&small) == 0 && TwfAimResolverSubmitCandidateV1(&large) == 0
        && TwfAimResolverSubmitCandidateV1(&dead) == 0 && TwfAimResolverSubmitCandidateV1(&hidden) == 0, "candidate submit");

    auto request = slot(75, 45, 0, {0, 100, 0});
    TwfAimSolutionV1 solution{};
    solution.struct_size = sizeof(solution);
    check(TwfAimResolverResolveSlotV1(&request, &solution) == TWF_AIM_OK, "native resolve succeeds");
    check(solution.target_token == 22 && solution.rank == 1, "largest visible living target wins");
    const TwfVec3V1 expected = {1500.0, 200.0, 0.0};
    const double expected_length = std::sqrt(expected.x * expected.x + expected.y * expected.y);
    check(std::fabs(solution.direction.x - expected.x / expected_length) < 1e-7
        && std::fabs(solution.direction.y - expected.y / expected_length) < 1e-7,
        "direction is raw muzzle-to-center and independent of projectile speed or target velocity");
    check(solution.target_center.y == 300 && solution.target_velocity.y == 100, "target kinematics returned for firing layer");

    request = slot(0, 0, 5.0, {0, 0, 0});
    check(TwfAimResolverResolveSlotV1(&request, &solution) == TWF_AIM_NO_TARGET, "slot cone rejects both ranked creatures");

    TwfAimResolverClearV1();
    const auto health_big = candidate(101, {1000, 200, 0}, 0, 10000, TWF_AIM_CAND_VISIBLE | TWF_AIM_CAND_ALIVE);
    const auto health_small = candidate(102, {1000, 300, 0}, 0, 300, TWF_AIM_CAND_VISIBLE | TWF_AIM_CAND_ALIVE);
    check(TwfAimResolverSubmitCandidateV1(&health_big) == 0 && TwfAimResolverSubmitCandidateV1(&health_small) == 0, "health fallback submit");
    request = slot(75, 45, 0);
    request.reticle_half_angle_radians = 20.0 * kPi / 180.0;
    check(TwfAimResolverResolveSlotV1(&request, &solution) == TWF_AIM_OK && solution.target_token == 101,
        "unknown physical size falls back to largest maximum health");

    request.struct_size = 1;
    check(TwfAimResolverResolveSlotV1(&request, &solution) == TWF_AIM_INVALID, "invalid abi rejected");
    if (!fail) std::cout << "PASS native AimResolver: projectile-independent selection, visibility/liveness, size/health ranking and per-slot reach\n";
    return fail ? 1 : 0;
}
