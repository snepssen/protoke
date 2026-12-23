#ifndef PROTOKE_ORT_H
#define PROTOKE_ORT_H

#include "onnxruntime_c_api.h"

/// Opens the ONNX Runtime library at `path` and returns its C API, or NULL
/// with a reason in `error`. The library stays open for the process.
const OrtApi *protoke_ort_api(const char *path, const char **version, const char **error);

#endif
