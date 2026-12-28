#ifndef FLSPEAK_CORE_H
#define FLSPEAK_CORE_H
#ifdef __cplusplus
extern "C" {
#endif
char *fls_ios_call(const char *request);
void fls_ios_free(char *response);
#ifdef __cplusplus
}
#endif
#endif
