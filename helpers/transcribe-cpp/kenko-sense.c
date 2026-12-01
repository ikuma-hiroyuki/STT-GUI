#include <stdio.h>
#include <stdlib.h>
#include "transcribe.h"

static void check(transcribe_status status) {
    if (status != 0) {
        fprintf(stderr, "%s\n", transcribe_status_string(status));
        exit(1);
    }
}

int main(int argc, char **argv) {
    struct transcribe_model *model = NULL;
    struct transcribe_session *session = NULL;
    struct transcribe_run_params params;
    transcribe_run_params_init(&params);
    params.language = "ja";
    check(transcribe_model_load_file(argv[1], NULL, &model));
    check(transcribe_session_init(model, NULL, &session));
    float *audio = malloc(16000 * 30 * sizeof(float));
    if (!audio) return 1;
    for (int i = 2; i < argc; ++i) {
        FILE *input = fopen(argv[i], "rb");
        if (!input) return 1;
        int samples = (int)fread(audio, sizeof(float), 16000 * 30, input);
        fclose(input);
        check(transcribe_run(session, audio, samples, &params));
        printf("%s\n", transcribe_full_text(session));
    }
    free(audio);
    transcribe_session_free(session);
    transcribe_model_free(model);
    return 0;
}
