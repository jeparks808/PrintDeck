// PrintDeck's entry point to CuraEngine 15.04.6 (AGPL-3.0; source in this folder, PrintDeck's changes from
// legacy/engine/printdeck.patch plus the in-app driver pd_cura.cpp and logoutput.cpp).
#ifndef PDCURA_H
#define PDCURA_H

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*PDCuraLogFn)(void *user, const char *line);
typedef void (*PDCuraProgressFn)(void *user, const char *phase, int value, int max);

// Slices `stl` with the CuraEngine config file `config` into `out` (G-code). Messages (including "Print time: <s>"
// and "Filament: <mm>") go to `log`, progress ("optimized", "process", "inset", "skin", "export") to `progress`.
// Setting *cancel to non-zero stops it at the next progress report. One slice at a time (the engine has globals).
// Returns 0 on success, 1 on failure, 2 if cancelled.
int PDCuraSlice(const char *config, const char *stl, const char *out,
                PDCuraLogFn log, PDCuraProgressFn progress, void *user, volatile int *cancel);

#ifdef __cplusplus
}
#endif
#endif
