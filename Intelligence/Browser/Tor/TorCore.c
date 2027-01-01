#include "TorCore.h"
// The library is built from github.com/iCepa/Tor.framework 409.18.1. See Vendor/Tor.
#if __has_include("../../../Vendor/Tor/tor_api.h")
#include "../../../Vendor/Tor/tor_api.h"
#define VX_TOR 1
#endif

#ifdef VX_TOR
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
static atomic_int running, used;
typedef struct { tor_main_configuration_t *set; char **words; } Job;
static void *run(void *raw) {
    Job *job = raw;
    pthread_setname_np("xythera.tor");
    tor_run_main(job->set);
    atomic_store(&running, 0);
    // Tor keeps pointing at its own words, and the process keeps them as well.
    tor_main_configuration_free(job->set);
    free(job);
    return NULL;
}
bool VXTorPresent(void) { return true; }
const char *VXTorVersion(void) { return tor_api_get_provider_version(); }
bool VXTorRunning(void) { return atomic_load(&running); }
int VXTorStart(int count, const char *const *words) {
    if (atomic_exchange(&used, 1)) return -1;
    Job *job = calloc(1, sizeof(Job));
    job->set = tor_main_configuration_new();
    job->words = calloc((size_t)count + 1, sizeof(char *));
    for (int i = 0; i < count; i++) job->words[i] = strdup(words[i]);
    if (!job->set || tor_main_configuration_set_command_line(job->set, count, job->words)) return -1;
    int control = tor_main_configuration_setup_control_socket(job->set);
    if (control < 0) return -1;
    pthread_attr_t set; pthread_t thread;
    pthread_attr_init(&set);
    pthread_attr_setstacksize(&set, 2 << 20);
    pthread_attr_setdetachstate(&set, PTHREAD_CREATE_DETACHED);
    atomic_store(&running, 1);
    if (pthread_create(&thread, &set, run, job)) { atomic_store(&running, 0); return -1; }
    return control;
}
#else
bool VXTorPresent(void) { return false; }
const char *VXTorVersion(void) { return ""; }
bool VXTorRunning(void) { return false; }
int VXTorStart(int count, const char *const *words) { (void)count; (void)words; return -1; }
#endif
