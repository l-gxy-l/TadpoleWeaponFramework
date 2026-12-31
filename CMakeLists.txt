cmake_minimum_required(VERSION 3.22)
project(TadpoleWeaponFramework LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
add_subdirectory(deps)

add_library(TadpoleWeaponFramework SHARED
    src/dllmain.cpp
    src/twf_progress_bar_driver.cpp
    src/twf_arc_mask_driver.cpp
    src/twf_weapon_inventory_binding.cpp
    src/twf_native_gateway.cpp
    src/twf_native_gateway_runtime.cpp
    src/twf_aim_resolver.cpp
    src/twf_aim_resolver_runtime.cpp)
target_link_libraries(TadpoleWeaponFramework PUBLIC TadpoleWeaponFrameworkDeps)
target_include_directories(TadpoleWeaponFramework PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/TadpoleWeaponFramework/include")
target_compile_definitions(TadpoleWeaponFramework PRIVATE TWF_GATEWAY_BUILD)
set_target_properties(TadpoleWeaponFramework PROPERTIES OUTPUT_NAME "main" PREFIX "")

add_executable(TwfNativeGatewayTests tests/native_gateway_tests.cpp src/twf_native_gateway.cpp)
target_include_directories(TwfNativeGatewayTests PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/TadpoleWeaponFramework/include")
target_compile_definitions(TwfNativeGatewayTests PRIVATE TWF_GATEWAY_BUILD)

add_executable(TwfAimResolverTests tests/native_aim_resolver_tests.cpp src/twf_aim_resolver.cpp)
target_include_directories(TwfAimResolverTests PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/TadpoleWeaponFramework/include")
