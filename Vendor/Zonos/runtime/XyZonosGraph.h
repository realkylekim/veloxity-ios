#pragma once
#include "ggml-backend.h"

// Only the graph and codec translation units in this target route through
// this function. The app's resident llama runtime keeps its own GGML API.
ggml_status xyz_checked_graph_compute(ggml_backend_t backend, ggml_cgraph *graph);
