// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:dart_mobile_device/shared/device/models/device_endpoint.dart';
import 'package:dart_mobile_device/shared/network/device_sockets.dart';
import 'package:dart_mobile_device/src/target/iphone/device/tunnel/userspace_tunnel_transport.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';

/// Transport for iOS 15/16 devices: everything runs over the lockdown/usbmux
/// services, with the same loopback relays the userspace transport uses.
///
/// Pre-iOS 17 has no RSD, so the kernel tunnel and `--userspace` do not apply.
/// `debugserver start-server --udid … --local-port …` opens
/// `com.apple.debugserver.DVTSecureSocketProxy` over lockdown, `developer dvt
/// launch --udid …` drives the same lockdown DVT channel, and `usbmux forward`
/// republishes the app's VM Service port on loopback.
@internal
class LockdownTransport extends UserspaceTunnelTransport {
  LockdownTransport({
    required super.pymd,
    required super.udid,
    required super.sockets,
  });

  @override
  List<String> get pymdDeviceArgs => ['--udid', udid];

  /// Plain lockdown selections are cheap and safe to reuse for side-channel
  /// lookups (no tunnel is built for them).
  @override
  List<String>? get sideChannelDeviceArgs => pymdDeviceArgs;

  @override
  String get description => 'lockdown transport over usbmux (loopback relays)';

  bool _diskImageChecked = false;

  @override
  Future<DeviceEndpoint> debugproxyEndpoint() async {
    await _ensureDeveloperDiskImageMounted();
    return super.debugproxyEndpoint();
  }

  /// debugproxy only exists once the Developer Disk Image is mounted. iOS
  /// 15/16 devices often boot without it, so mount it before the first relay.
  Future<void> _ensureDeveloperDiskImageMounted() async {
    if (_diskImageChecked) return;
    _diskImageChecked = true;
    try {
      await pymd.runner.log.logStep(
        'Mounting Developer Disk Image',
        () => pymd.run([
          'mounter',
          'auto-mount',
          '--udid',
          udid,
        ], timeout: const Duration(seconds: 60)),
      );
    } on Object catch (e) {
      // Already-mounted and legacy-image cases land here; the relay start
      // below reports the real failure if debugproxy is still unavailable.
      pymd.runner.log.logTrace('mounter auto-mount failed: $e');
    }
  }
}
