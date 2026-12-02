/** PrintDeck's in-app driver for CuraEngine: main.cpp's work for one model, without exit(). AGPLv3. */
#include <string.h>
#include <stdexcept>
#include <mutex>
#include <vector>
#include <string>

#include "utils/gettime.h"
#include "utils/logoutput.h"
#include "sliceDataStorage.h"
#include "modelFile/modelFile.h"
#include "settings.h"
#include "optimizedModel.h"
#include "multiVolumes.h"
#include "polygonOptimizer.h"
#include "slicer.h"
#include "layerPart.h"
#include "inset.h"
#include "skin.h"
#include "infill.h"
#include "bridge.h"
#include "support.h"
#include "pathOrderOptimizer.h"
#include "skirt.h"
#include "raft.h"
#include "comb.h"
#include "gcodeExport.h"
#include "fffProcessor.h"
#include "../include/PDCura.h"

namespace cura {
extern PDCuraLogFn pdLog;
extern PDCuraProgressFn pdProgress;
extern void *pdUser;
extern volatile int *pdCancel;
}

static std::mutex pdOne;

extern "C" int PDCuraSlice(const char *configPath, const char *stl, const char *out,
                           PDCuraLogFn log, PDCuraProgressFn progress, void *user, volatile int *cancel)
{
    std::lock_guard<std::mutex> lock(pdOne);
    using namespace cura;
    pdLog = log; pdProgress = progress; pdUser = user; pdCancel = cancel;
    static bool once = false;
    if (!once) { increaseVerboseLevel(); enableProgressLogging(); once = true; }
    int rc = 0;
    try {
        ConfigSettings config;
        if (!config.readSettings(configPath)) { logError("Couldn't read the slicer settings.\n"); rc = 1; }
        else {
            fffProcessor processor(config);
            if (!processor.setTargetFile(out)) { logError("Couldn't write %s\n", out); rc = 1; }
            else {
                std::vector<std::string> files;
                files.push_back(stl);
                if (!processor.processFile(files)) { logError("Couldn't load the model.\n"); rc = 1; }
                else processor.finalize();
            }
        }
    } catch (std::exception &e) {
        rc = strcmp(e.what(), "cancelled") == 0 ? 2 : 1;
        if (rc == 1) logError("Slicing failed: %s\n", e.what());
    } catch (...) {
        logError("Slicing failed (internal error).\n");
        rc = 1;
    }
    pdLog = nullptr; pdProgress = nullptr; pdUser = nullptr; pdCancel = nullptr;
    return rc;
}
