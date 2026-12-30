// Copyright 2019 The Fuchsia Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "src/ui/scenic/lib/utils/validate_eventpair.h"

#include <lib/syslog/cpp/macros.h>

namespace utils {

bool validate_eventpair(const zx::eventpair& a_object, zx_rights_t a_rights,
                        const zx::eventpair& b_object, zx_rights_t b_rights) {
  if (zx_handle_check_valid(a_object.get()) != ZX_OK) {
    return false;  // bad handle
  }

  if (zx_handle_check_valid(b_object.get()) != ZX_OK) {
    return false;  // bad handle
  }

  zx_info_handle_basic_t a_info{};
  if (a_object.get_info(ZX_INFO_HANDLE_BASIC, &a_info, sizeof(a_info), nullptr, nullptr) != ZX_OK) {
    return false;  // no info
  }
  if (a_info.rights != a_rights) {
    return false;  // unexpected rights
  }

  zx_info_handle_basic_t b_info{};
  if (b_object.get_info(ZX_INFO_HANDLE_BASIC, &b_info, sizeof(b_info), nullptr, nullptr) != ZX_OK) {
    return false;  // no info
  }
  if (b_info.rights != b_rights) {
    return false;  // unexpected rights
  }

  if (a_info.koid != b_info.related_koid) {
    return false;  // unrelated eventpair
  }

  return true;
}

static bool validate_viewref(const zx::eventpair& control_ref, const zx::eventpair& view_ref) {
  const zx_rights_t tight_rights = ZX_DEFAULT_EVENTPAIR_RIGHTS & (~ZX_RIGHT_DUPLICATE);
  bool tight = validate_eventpair(control_ref, tight_rights, view_ref, ZX_RIGHTS_BASIC);
  if (tight) {
    return true;
  }

  bool loose =
      validate_eventpair(control_ref, ZX_DEFAULT_EVENTPAIR_RIGHTS, view_ref, ZX_RIGHTS_BASIC);
  if (loose) {
    FX_LOGS(INFO) << "ViewRefControl is LOOSE.";
    return true;
  }

  // zCore #1062 diag: dump the actual handle state on failure.
  {
    zx_info_handle_basic_t c_info{}, v_info{};
    bool c_ok = control_ref.get_info(ZX_INFO_HANDLE_BASIC, &c_info, sizeof(c_info),
                                     nullptr, nullptr) == ZX_OK;
    bool v_ok = view_ref.get_info(ZX_INFO_HANDLE_BASIC, &v_info, sizeof(v_info),
                                   nullptr, nullptr) == ZX_OK;
    FX_LOGS(ERROR) << "zcore-diag: ViewRef validation FAILED:"
                   << " control_valid=" << (zx_handle_check_valid(control_ref.get()) == ZX_OK)
                   << " view_valid=" << (zx_handle_check_valid(view_ref.get()) == ZX_OK)
                   << " control_info_ok=" << c_ok
                   << " view_info_ok=" << v_ok;
    if (c_ok) {
      FX_LOGS(ERROR) << "zcore-diag: control_ref: rights=0x" << std::hex << c_info.rights
                     << " (want 0x" << tight_rights << " or 0x" << ZX_DEFAULT_EVENTPAIR_RIGHTS
                     << ") koid=" << std::dec << c_info.koid
                     << " related_koid=" << c_info.related_koid
                     << " type=" << c_info.type;
    }
    if (v_ok) {
      FX_LOGS(ERROR) << "zcore-diag: view_ref: rights=0x" << std::hex << v_info.rights
                     << " (want 0x" << ZX_RIGHTS_BASIC << std::dec << ")"
                     << " koid=" << v_info.koid
                     << " related_koid=" << v_info.related_koid
                     << " type=" << v_info.type;
    }
    if (c_ok && v_ok) {
      FX_LOGS(ERROR) << "zcore-diag: related_koid_match="
                     << (c_info.koid == v_info.related_koid);
    }
  }

  FX_LOGS(INFO) << "ViewRefControl is invalid.";
  return false;
}

bool validate_viewref(const fuchsia_ui_views::ViewRefControl& control_ref,
                      const fuchsia_ui_views::ViewRef& view_ref) {
  return validate_viewref(control_ref.reference(), view_ref.reference());
}

bool validate_viewref(const fuchsia_ui_views::wire::ViewRefControl& control_ref,
                      const fuchsia_ui_views::wire::ViewRef& view_ref) {
  return validate_viewref(control_ref.reference, view_ref.reference);
}

}  // namespace utils
