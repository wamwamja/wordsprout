import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api_client.dart';
import 'errors.dart';

enum HostLink { connecting, connected, offline, unauthorized }

/// One monitor for the active host, independent of review routes and data refreshes.
class HostHeartbeat extends ValueNotifier<HostLink> {
  HostHeartbeat() : super(HostLink.connecting);

  static const interval = Duration(seconds: 5);
  static const timeout = Duration(seconds: 3);
  static const failureLimit = 3;

  Timer? _timer;
  DesktopApi? _api;
  int _failures = 0;
  int _generation = 0;

  void watch(DesktopApi? api) {
    _timer?.cancel();
    _generation++;
    _api = api;
    _failures = 0;
    value = HostLink.connecting;
    if (api != null) {
      _timer = Timer.periodic(interval, (_) => unawaited(_probe(api)));
    }
  }

  /// A successful session read also proves reachability. Discard any older
  /// probe that might still time out after this response.
  void confirm(DesktopApi api) {
    if (!identical(api, _api) || value == HostLink.unauthorized) return;
    _generation++;
    _failures = 0;
    value = HostLink.connected;
  }

  Future<void> _probe(DesktopApi api) async {
    final generation = _generation;
    try {
      await api.ping().timeout(timeout);
    } on Object catch (error) {
      if (generation != _generation) return;
      if (error is ApiException && error.unauthorized) {
        _timer?.cancel();
        value = HostLink.unauthorized;
      } else if (error is ApiException && error.busy) {
        // The host is reachable even while its database is occupied.
        confirm(api);
      } else if (++_failures >= failureLimit) {
        value = HostLink.offline;
      }
      return;
    }
    if (generation == _generation) confirm(api);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _generation++;
    _api = null;
    super.dispose();
  }
}
