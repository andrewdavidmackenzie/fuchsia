// Copyright 2026 The Fuchsia Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

//! macOS backend for usb_rs.
//!
//! The real backend talks to Linux's usbdevfs, which has no macOS
//! equivalent. This stub lets host tools that link usb_rs (ffx fastboot and
//! USB discovery, zedmon) build on macOS hosts: device discovery reports no
//! devices and interface operations return errors, which is how those tools
//! already handle a machine with no usable USB backend.

use std::sync::OnceLock;

use futures::stream::Stream;

use crate::{DeviceDescriptor, DeviceEvent, DeviceHandle, Error, InterfaceDescriptor, Result,
            UsbSpeed, ZeroPacket};

pub struct DeviceHandleInner {
    pub(crate) hdl: String,
    pub(crate) serial: OnceLock<Option<String>>,
}

impl DeviceHandleInner {
    pub fn debug_name(&self) -> String {
        self.hdl.clone()
    }

    pub fn serial(&self) -> Option<String> {
        self.serial.get_or_init(|| None).clone()
    }

    pub fn sysfs_path(&self) -> Option<std::path::PathBuf> {
        None
    }

    pub fn speed(&self) -> Option<UsbSpeed> {
        None
    }

    pub fn scan_interfaces(
        &self,
        _urb_pool_size: usize,
        _f: impl Fn(&DeviceDescriptor, &InterfaceDescriptor) -> bool,
    ) -> Result<Interface> {
        Err(Error::InterfaceNotFound)
    }
}

/// Represents a single open USB interface. None can be opened on macOS.
pub struct Interface;

impl Interface {
    pub fn endpoints(&self) -> impl std::iter::Iterator<Item = crate::Endpoint> + '_ {
        std::iter::empty()
    }
}

pub struct BulkInEndpoint;

impl BulkInEndpoint {
    pub async fn read(&self, _buf: &mut [u8]) -> Result<usize> {
        Err(Error::InterfaceNotFound)
    }

    pub fn to_stream(
        self,
        _buffer_size: usize,
        _buffer_count: usize,
    ) -> impl Stream<Item = Result<Vec<u8>>> {
        futures::stream::pending()
    }
}

pub struct BulkOutEndpoint;

impl BulkOutEndpoint {
    pub async fn write(&self, _buf: &[u8], _zero_packet: ZeroPacket) -> Result<()> {
        Err(Error::InterfaceNotFound)
    }

    pub async fn write_defer_wait<'s>(
        &'s self,
        _buf: &[u8],
        _zero_packet: ZeroPacket,
    ) -> Result<std::pin::Pin<Box<dyn Future<Output = Result<()>> + Send + 's>>> {
        Err(Error::InterfaceNotFound)
    }

    pub fn try_write_defer_wait(
        &self,
        _buf: &[u8],
        _zero_packet: ZeroPacket,
    ) -> Result<Option<std::pin::Pin<Box<dyn Future<Output = Result<()>> + Send>>>> {
        Ok(None)
    }
}

pub struct ControlEndpoint;

pub struct InterruptEndpoint;

pub struct IsochronousEndpoint;

/// Lists all USB devices currently on the bus.
pub fn enumerate_devices() -> Result<Vec<DeviceHandle>> {
    Ok(vec![])
}

/// Directly finds the USB DeviceHandle for a specific serial number.
pub fn find_device_by_serial(_serial: &str) -> Result<Option<DeviceHandle>> {
    Ok(None)
}

/// Waits for USB devices to appear on the bus. None ever appear on macOS.
pub fn wait_for_devices(
    _notify_added: bool,
    _notify_removed: bool,
) -> Result<impl Stream<Item = Result<DeviceEvent>>> {
    Ok(futures::stream::pending())
}
