#include "protoke_ort.h"
#include "CPlatform.h"
#include <stddef.h>

const OrtApi *protoke_ort_api(const char *path, const char **version, const char **error) {
    void *library = protoke_library(path, error);
    if (!library) return NULL;
    typedef const OrtApiBase *(ORT_API_CALL *GetApiBase)(void);
    GetApiBase base = (GetApiBase)protoke_symbol(library, "OrtGetApiBase");
    if (!base) {
        *error = "the library is not ONNX Runtime";
        return NULL;
    }
    *version = base()->GetVersionString();
    const OrtApi *api = base()->GetApi(ORT_API_VERSION);
    if (!api) *error = "the library is older than ONNX Runtime 1.24";
    return api;
}
