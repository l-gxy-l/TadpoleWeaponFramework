#pragma once
#include <stdint.h>
#ifdef _WIN32
#define TWF_AIM_CALL __cdecl
#define TWF_AIM_API __declspec(dllexport)
#else
#define TWF_AIM_CALL
#define TWF_AIM_API
#endif
#ifdef __cplusplus
extern "C" {
#endif

#define TWF_AIM_RESOLVER_ABI_VERSION 1u

typedef struct TwfVec3V1
{
    double x, y, z;
} TwfVec3V1;

enum
{
    TWF_AIM_CAND_VISIBLE = 1u,
    TWF_AIM_CAND_ALIVE = 2u,
    TWF_AIM_CAND_SIZE_KNOWN = 4u,
};

/* Vehicle-weapon target data. Projectile speed and launch velocity are
 * deliberately absent: they belong to the projectile motion layer and must
 * not decide which visible creature AutoAim selects. */
typedef struct TwfAimCandidateV1
{
    uint32_t struct_size;
    uint32_t flags;
    uint64_t target_token;
    TwfVec3V1 center;
    TwfVec3V1 velocity;
    double radius;
    double max_health;
    double distance;
    double angle;
} TwfAimCandidateV1;

typedef struct TwfAimSlotRequestV1
{
    uint32_t struct_size;
    uint32_t abi_version;
    uint64_t slot_token;
    TwfVec3V1 camera_origin;
    TwfVec3V1 camera_forward;
    TwfVec3V1 muzzle;
    TwfVec3V1 neutral_forward;
    TwfVec3V1 neutral_right;
    TwfVec3V1 neutral_up;
    double reticle_half_angle_radians;
    double max_distance_cm;
    /* If both yaw and pitch are > 0, the slot uses its calibrated horizontal
     * and pitch limits. Otherwise slot_cone_half_angle_radians is a circular
     * cone around neutral_forward. */
    double slot_max_yaw_degrees;
    double slot_max_pitch_degrees;
    double slot_cone_half_angle_radians;
} TwfAimSlotRequestV1;

enum
{
    TWF_AIM_OK = 0,
    TWF_AIM_NO_TARGET = 1,
    TWF_AIM_INVALID = 2,
    TWF_AIM_UNSOLVABLE = 3,
    /* Runtime-level state: AutoAim enabled, no target; consume static neutral
     * vehicle-forward at a 120m point without continuous target/publish work. */
    TWF_AIM_NEUTRAL = 4,
};

typedef struct TwfAimSolutionV1
{
    uint32_t struct_size;
    uint32_t status;
    uint64_t target_token;
    uint32_t rank;
    uint32_t reserved;
    /* Unit direction from this slot's muzzle to the target center. Moving
     * target lead and carrier-velocity compensation are applied later by the
     * firing layer using target_center/target_velocity. */
    TwfVec3V1 direction;
    TwfVec3V1 target_center;
    TwfVec3V1 target_velocity;
    double target_radius;
    double target_max_health;
} TwfAimSolutionV1;

TWF_AIM_API uint32_t TWF_AIM_CALL TwfAimResolverAbiVersionV1(void);
TWF_AIM_API int32_t TWF_AIM_CALL TwfAimResolverClearV1(void);
TWF_AIM_API int32_t TWF_AIM_CALL TwfAimResolverSubmitCandidateV1(const TwfAimCandidateV1* candidate);
TWF_AIM_API int32_t TWF_AIM_CALL TwfAimResolverResolveSlotV1(const TwfAimSlotRequestV1* request, TwfAimSolutionV1* out_solution);

#ifdef __cplusplus
}
#endif
