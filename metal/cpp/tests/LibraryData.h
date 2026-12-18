// The C++ check of libraries from data, URLs and paths (LibraryData.cpp),
// for the Swift test that runs it.

#pragma once

#ifdef __cplusplus
extern "C" {
#endif

/// Makes libraries through the metal-cpp-compatible headers from MSL source
/// as data (dispatch_data_t), as a file's URL and as its path (the file
/// written in `directory`), and checks that a .metallib's bytes, data that
/// isn't text and a missing file are refused with an NS::Error saying why.
/// NULL where all of it holds, else what didn't.
const char *isomer_metal_cpp_library_data_check(const char *directory);

#ifdef __cplusplus
}
#endif
