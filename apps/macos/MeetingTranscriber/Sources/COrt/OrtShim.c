#include "OrtShim.h"
#include "onnxruntime_c_api.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct OrtEngine {
    const OrtApi *api;
    OrtEnv *env;
    OrtSessionOptions *opts;
    OrtSession *session;
    OrtMemoryInfo *mem;
    char *input_name;
    char *output_name;
};

static void put_err(char *err, size_t err_len, const char *msg) {
    if (!err || err_len == 0) return;
    snprintf(err, err_len, "%s", msg ? msg : "unknown error");
}

static int fail_status(const OrtApi *api, OrtStatus *st, char *err, size_t err_len) {
    if (!st) return 0;
    put_err(err, err_len, api->GetErrorMessage(st));
    api->ReleaseStatus(st);
    return 1;
}

OrtEngine *ort_engine_new(const char *model_path, char *err, size_t err_len) {
    const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    if (!api) {
        put_err(err, err_len, "ONNX Runtime API unavailable");
        return NULL;
    }
    OrtEngine *e = calloc(1, sizeof(OrtEngine));
    if (!e) {
        put_err(err, err_len, "out of memory");
        return NULL;
    }
    e->api = api;
    if (fail_status(api, api->CreateEnv(ORT_LOGGING_LEVEL_WARNING, "meeting-transcriber", &e->env), err, err_len)) goto fail;
    if (fail_status(api, api->CreateSessionOptions(&e->opts), err, err_len)) goto fail;
    if (fail_status(api, api->SetIntraOpNumThreads(e->opts, 2), err, err_len)) goto fail;
    if (fail_status(api, api->SetSessionGraphOptimizationLevel(e->opts, ORT_ENABLE_ALL), err, err_len)) goto fail;
    if (fail_status(api, api->CreateSession(e->env, model_path, e->opts, &e->session), err, err_len)) goto fail;
    if (fail_status(api, api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &e->mem), err, err_len)) goto fail;

    OrtAllocator *alloc = NULL;
    if (fail_status(api, api->GetAllocatorWithDefaultOptions(&alloc), err, err_len)) goto fail;
    if (fail_status(api, api->SessionGetInputName(e->session, 0, alloc, &e->input_name), err, err_len)) goto fail;
    if (fail_status(api, api->SessionGetOutputName(e->session, 0, alloc, &e->output_name), err, err_len)) goto fail;
    return e;
fail:
    ort_engine_free(e);
    return NULL;
}

int ort_embed(OrtEngine *engine, const float *feats, int frames, float *emb256, char *err, size_t err_len) {
    if (!engine || !feats || frames <= 0 || !emb256) {
        put_err(err, err_len, "invalid embedding arguments");
        return -1;
    }
    const OrtApi *api = engine->api;
    int64_t shape[3] = {1, frames, 80};
    OrtValue *input = NULL;
    OrtStatus *st = api->CreateTensorWithDataAsOrtValue(
        engine->mem, (void *)feats, (size_t)frames * 80 * sizeof(float),
        shape, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &input);
    if (fail_status(api, st, err, err_len)) return -1;

    const char *in_names[] = {engine->input_name};
    const char *out_names[] = {engine->output_name};
    OrtValue *output = NULL;
    st = api->Run(engine->session, NULL, in_names, (const OrtValue *const *)&input, 1, out_names, 1, &output);
    api->ReleaseValue(input);
    if (fail_status(api, st, err, err_len)) return -1;

    float *data = NULL;
    st = api->GetTensorMutableData(output, (void **)&data);
    if (fail_status(api, st, err, err_len)) {
        api->ReleaseValue(output);
        return -1;
    }
    memcpy(emb256, data, 256 * sizeof(float));
    api->ReleaseValue(output);
    return 0;
}

void ort_engine_free(OrtEngine *engine) {
    if (!engine) return;
    const OrtApi *api = engine->api;
    OrtAllocator *alloc = NULL;
    if (api) {
        OrtStatus *st = api->GetAllocatorWithDefaultOptions(&alloc);
        if (st) api->ReleaseStatus(st);
    }
    if (engine->input_name && alloc) {
        OrtStatus *st = api->AllocatorFree(alloc, engine->input_name);
        if (st) api->ReleaseStatus(st);
    }
    if (engine->output_name && alloc) {
        OrtStatus *st = api->AllocatorFree(alloc, engine->output_name);
        if (st) api->ReleaseStatus(st);
    }
    if (engine->session) api->ReleaseSession(engine->session);
    if (engine->opts) api->ReleaseSessionOptions(engine->opts);
    if (engine->mem) api->ReleaseMemoryInfo(engine->mem);
    if (engine->env) api->ReleaseEnv(engine->env);
    free(engine);
}
