#pragma once
#include <rime_api.h>

// Bind the packaged plugin at link time. Never discover executable plugins
// from writable configuration directories.
static inline int TRInitialize(const char *shared, const char *user) {
    static const char *modules[] = {"default", "octagram", NULL};
    RIME_STRUCT(RimeTraits, traits);
    traits.shared_data_dir = shared;
    traits.user_data_dir = user;
    traits.distribution_name = "Tactora";
    traits.distribution_code_name = "Tactora";
    traits.app_name = "rime.tactora";
    traits.min_log_level = 3;
    traits.log_dir = "";
    traits.modules = modules;
    RimeApi *api = rime_get_api();
    if (!RIME_API_AVAILABLE(api, highlight_candidate) ||
        !RIME_API_AVAILABLE(api, candidate_list_from_index)) return 0;
    api->setup(&traits);
    api->initialize(&traits);
    return api->find_module("octagram") != NULL;
}

static inline int TRContext(RimeSessionId session, RimeContext *context) {
    RIME_STRUCT_INIT(RimeContext, *context);
    return rime_get_api()->get_context(session, context);
}

static inline int TRCommit(RimeSessionId session, RimeCommit *commit) {
    RIME_STRUCT_INIT(RimeCommit, *commit);
    return rime_get_api()->get_commit(session, commit);
}
