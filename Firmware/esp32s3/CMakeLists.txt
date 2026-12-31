# The firmware of the AtomS3 Lite (docs/32). Built by scripts/build-firmware-atoms3.sh with ESP-IDF 6.1.1.
cmake_minimum_required(VERSION 3.24)
include($ENV{IDF_PATH}/tools/cmake/project.cmake)
idf_build_set_property(MINIMAL_BUILD ON)
# Else the state of the repository would be in it, and change its bytes.
set(PROJECT_VER 1)
project(hanalima_atoms3)
