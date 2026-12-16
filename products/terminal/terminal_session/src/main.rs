// Copyright 2026 The Fuchsia Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

//! Proposes the terminal product's main element at startup.
//!
//! The zCore `terminal` product has no element CLI and the stock
//! `tiles-session` reads its element URL from its own structured config,
//! which assembly cannot override for a prebuilt package. Rather than
//! patching a shared component, this product-owned session proposes the
//! element itself and then stays alive as the session component.
//!
//! The display path is entirely `element_manager` + `tiling_wm` (see the
//! component manifest); this program only has to ask for the element.

use anyhow::{Context as _, Error};
use fidl_fuchsia_element as element;
use fuchsia_component::client::connect_to_protocol;

/// The element this product starts. Kept in this product-owned component so
/// no shared manifest/config needs a product-specific default.
const MAIN_ELEMENT_URL: &str = "fuchsia-pkg://fuchsia.com/terminal#meta/terminal.cm";

#[fuchsia::main(logging = true)]
async fn main() -> Result<(), Error> {
    let manager = connect_to_protocol::<element::ManagerMarker>()
        .context("connect to fuchsia.element.Manager")?;

    let spec = element::Spec {
        component_url: Some(MAIN_ELEMENT_URL.to_string()),
        annotations: Some(vec![element::Annotation {
            key: element::AnnotationKey {
                namespace: "element_manager".to_string(),
                value: "name".to_string(),
            },
            value: element::AnnotationValue::Text("main".to_string()),
        }]),
        ..Default::default()
    };

    manager
        .propose_element(spec, None)
        .await
        .context("propose_element(MAIN_ELEMENT_URL)")?
        .map_err(|e| anyhow::anyhow!("propose_element rejected: {e:?}"))?;

    tracing::info!("proposed element {MAIN_ELEMENT_URL}");

    // The session component must stay alive for as long as the session exists;
    // all real work happens in element_manager and tiling_wm.
    std::future::pending::<()>().await;
    Ok(())
}
