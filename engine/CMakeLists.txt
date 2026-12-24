# Builds OrcaSlicer's slicing engine (libslic3r) without its app.
#
# Orca's own top-level CMakeLists.txt asks for Python, curl, OpenGL, GLFW, FFmpeg and more even with SLIC3R_GUI=OFF,
# though the engine uses none of them. This file sets up only what src/libslic3r needs and leaves Orca's sources untouched.
# Run build-deps.sh first.
cmake_minimum_required(VERSION 3.28)
project(StrataEngine C CXX OBJC OBJCXX)

set(ORCA ${CMAKE_CURRENT_SOURCE_DIR}/vendor/OrcaSlicer)
set(DEPS ${ORCA}/deps/build/arm64/OrcaSlicer_dep CACHE PATH "Where build-deps.sh installed the libraries")
foreach (sub "" "/usr/local")
    if (EXISTS ${DEPS}${sub}/include)
        set(CMAKE_PREFIX_PATH ${DEPS}${sub})
    endif ()
endforeach ()
set(CMAKE_IGNORE_PREFIX_PATH /opt/homebrew /usr/local /opt/local)
list(APPEND CMAKE_MODULE_PATH ${ORCA}/cmake/modules)

set(CMAKE_CXX_STANDARD 17)              # what Orca uses
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_FIND_FRAMEWORK LAST)
add_compile_options(-w)                 # not our code to tidy
add_compile_definitions($<$<NOT:$<CONFIG:Debug>>:NDEBUG> UNICODE _UNICODE)

# switches Orca's files read
set(SLIC3R_STATIC ON)
set(SLIC3R_GUI OFF)
set(SLIC3R_CAD OFF)
option(SLIC3R_PCH "Precompiled headers" ON)
include(${ORCA}/version.inc)
function(encoding_check)
endfunction()
function(slic3r_remap_configs)          # Windows only
endfunction()

set(Boost_USE_STATIC_LIBS ON)
set(Boost_NO_SYSTEM_PATHS TRUE)
cmake_policy(SET CMP0167 NEW)
find_package(Boost 1.83 REQUIRED COMPONENTS system filesystem thread log log_setup locale regex chrono atomic date_time iostreams program_options nowide)
find_package(Eigen3 5.0.1 REQUIRED)
add_library(boost_headeronly INTERFACE)
target_compile_definitions(boost_headeronly INTERFACE BOOST_ASIO_DISABLE_KQUEUE)
target_include_directories(boost_headeronly SYSTEM INTERFACE ${Boost_INCLUDE_DIRS})
add_library(boost_libs INTERFACE)
target_link_libraries(boost_libs INTERFACE boost_headeronly ${Boost_LIBRARIES})

set(TBB_STATIC 1)
find_package(TBB REQUIRED)
# Orca only uses OpenSSL's MD5, which include/openssl/md5.h takes from macOS. Nothing of OpenSSL is linked.
add_library(strata_md5 INTERFACE)
add_library(OpenSSL::Crypto ALIAS strata_md5)
find_package(ZLIB REQUIRED)
find_package(EXPAT REQUIRED)
find_package(PNG REQUIRED)
find_package(cereal REQUIRED)
if (NOT TARGET cereal::cereal)
    set_target_properties(cereal PROPERTIES IMPORTED_GLOBAL TRUE)
    add_library(cereal::cereal ALIAS cereal)
endif ()
find_package(NLopt 1.4 REQUIRED)
find_package(libnoise REQUIRED)
set(OPENVDB_USE_STATIC_LIBS ON)
set(USE_BLOSC TRUE)
find_package(OpenVDB 5.0 REQUIRED COMPONENTS openvdb)

include_directories(BEFORE ${CMAKE_CURRENT_SOURCE_DIR}/include)
include_directories(SYSTEM ${ORCA}/src ${ORCA}/deps_src)
foreach (lib agg ankerl earcut fast_float nanosvg nlohmann Shiny admesh clipper2 glu-libtess libigl libnest2d mcut miniz qhull qoi semver)
    add_subdirectory(${ORCA}/deps_src/${lib} orca/${lib} EXCLUDE_FROM_ALL)
endforeach ()
add_subdirectory(${ORCA}/src/libslic3r orca/libslic3r EXCLUDE_FROM_ALL)

# The engine Strata runs
add_executable(strata-engine orca/main.cpp orca/slicer.cpp orca/settings.cpp orca/cad.cpp nanosvg.cpp)
target_link_libraries(strata-engine PRIVATE libslic3r boost_libs)
add_custom_command(TARGET strata-engine POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_directory ${ORCA}/resources/info $<TARGET_FILE_DIR:strata-engine>/strata-engine-resources/info)

# M0 test slicer
add_executable(m0-slice spike/m0-slice.cpp nanosvg.cpp)
target_link_libraries(m0-slice PRIVATE libslic3r boost_libs)
target_compile_definitions(m0-slice PRIVATE ORCA_RESOURCES="${ORCA}/resources")
