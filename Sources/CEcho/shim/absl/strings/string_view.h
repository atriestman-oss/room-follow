// Stand-in for abseil's header, whose string_view is the standard one.
#pragma once
#include <string_view>

namespace absl {
using std::string_view;
}
