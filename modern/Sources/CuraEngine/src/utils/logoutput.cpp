/** Copyright (C) 2013 David Braam - Released under terms of the AGPLv3 License */
// PrintDeck: CuraEngine runs inside the app (iOS can't start helper programs), so its messages and progress go to
// the callbacks PDCuraSlice was given instead of stderr, and a cancelled slice stops at the next progress report.
#include <stdio.h>
#include <stdarg.h>
#include <stdexcept>

#include "logoutput.h"
#include "../../include/PDCura.h"

namespace cura {

static int verbose_level;
static bool progressLogging;
PDCuraLogFn pdLog;
PDCuraProgressFn pdProgress;
void *pdUser;
volatile int *pdCancel;

void increaseVerboseLevel()
{
    verbose_level++;
}

void enableProgressLogging()
{
    progressLogging = true;
}

static void emit(const char* fmt, va_list args)
{
    char buf[1024];
    vsnprintf(buf, sizeof buf, fmt, args);
    if (pdLog) pdLog(pdUser, buf);
    else { fputs(buf, stderr); fflush(stderr); }
}

void logError(const char* fmt, ...)
{
    va_list args;
    va_start(args, fmt);
    emit(fmt, args);
    va_end(args);
}

void log(const char* fmt, ...)
{
    if (verbose_level < 1)
        return;

    va_list args;
    va_start(args, fmt);
    emit(fmt, args);
    va_end(args);
}

void logProgress(const char* type, int value, int maxValue)
{
    if (pdCancel && *pdCancel)
        throw std::runtime_error("cancelled");
    if (!progressLogging)
        return;
    if (pdProgress) pdProgress(pdUser, type, value, maxValue);
}

}//namespace cura
