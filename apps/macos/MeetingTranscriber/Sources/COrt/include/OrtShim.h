#pragma once
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct OrtEngine OrtEngine;

OrtEngine *ort_engine_new(const char *model_path, char *err, size_t err_len);
/* feats: frames * 80 Kaldi-style log-mel features. Writes a 256-d embedding. Returns 0 on success. */
int ort_embed(OrtEngine *engine, const float *feats, int frames, float *emb256, char *err, size_t err_len);
void ort_engine_free(OrtEngine *engine);

#ifdef __cplusplus
}
#endif
