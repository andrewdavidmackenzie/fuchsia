// Copyright 2025 The Fuchsia Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

//! VSOCK connector stub for hosts without VSOCK socket support.

use crate::Resolution;
use crate::target_connector::{TargetConnection, TargetConnectionError, TargetConnector};
use ffx_config::{EnvironmentContext, TryFromEnvContext};
use futures::future::LocalBoxFuture;

#[derive(Debug)]
pub struct VSockConnector {
    cid: u32,
}

impl VSockConnector {
    pub fn new(cid: u32) -> Self {
        Self { cid }
    }
}

impl TryFromEnvContext for VSockConnector {
    fn try_from_env_context<'a>(
        env: &'a EnvironmentContext,
    ) -> LocalBoxFuture<'a, ffx_command_error::Result<Self>> {
        Box::pin(async {
            let resolution = Resolution::try_from_env_context(env).await?;
            let cid = resolution.vsock_cid().ok_or_else(|| {
                ffx_command_error::user_error!(
                    "query did not resolve a VSOCK CID. Resolved the following: {:?}",
                    resolution,
                )
            })?;
            Ok(VSockConnector::new(cid))
        })
    }
}

impl TargetConnector for VSockConnector {
    const CONNECTION_TYPE: &'static str = "VSOCK";

    async fn connect(&mut self) -> Result<TargetConnection, TargetConnectionError> {
        Err(TargetConnectionError::Fatal(anyhow::anyhow!(
            "VSOCK connections require a Linux host (target cid {})",
            self.cid
        )))
    }
}
