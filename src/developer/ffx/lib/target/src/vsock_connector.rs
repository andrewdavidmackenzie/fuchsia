// Copyright 2025 The Fuchsia Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

//! VSOCK target connections.
//!
//! VSOCK sockets only exist on Linux; the connector fails at connect time
//! on other hosts rather than at build time so the rest of the target
//! resolution machinery stays available.

#[cfg(target_os = "linux")]
mod linux;

#[cfg(target_os = "linux")]
pub use linux::*;

#[cfg(not(target_os = "linux"))]
mod stub;

#[cfg(not(target_os = "linux"))]
pub use stub::*;
