import 'package:flutter_test/flutter_test.dart';
import 'package:substitution/shared/services/local_network_permission.dart';

void main() {
  group('LocalNetworkPermission.isLocalAddress', () {
    test('accepts the private IPv4 ranges', () {
      for (final host in <String>[
        '10.0.0.5',
        '10.255.255.254',
        '172.16.3.9',
        '172.31.0.1',
        '192.168.178.20',
      ]) {
        expect(LocalNetworkPermission.isLocalAddress(host), isTrue, reason: host);
      }
    });

    test('rejects public IPv4 addresses', () {
      for (final host in <String>[
        '172.15.0.1',
        '172.32.0.1',
        '192.167.1.1',
        '8.8.8.8',
        '146.52.128.13',
      ]) {
        expect(LocalNetworkPermission.isLocalAddress(host), isFalse, reason: host);
      }
    });

    test('accepts loopback, link-local and mDNS style names', () {
      expect(LocalNetworkPermission.isLocalAddress('localhost'), isTrue);
      expect(LocalNetworkPermission.isLocalAddress('127.0.0.1'), isTrue);
      expect(LocalNetworkPermission.isLocalAddress('169.254.1.1'), isTrue);
      expect(LocalNetworkPermission.isLocalAddress('::1'), isTrue);
      expect(LocalNetworkPermission.isLocalAddress('[::1]'), isTrue);
      expect(LocalNetworkPermission.isLocalAddress('matrix.local'), isTrue);
      expect(LocalNetworkPermission.isLocalAddress('synology.lan'), isTrue);
      expect(LocalNetworkPermission.isLocalAddress('synBox'), isTrue);
    });

    test('rejects internet hosts and empty input', () {
      expect(LocalNetworkPermission.isLocalAddress('matrix.org'), isFalse);
      expect(LocalNetworkPermission.isLocalAddress('envs.net'), isFalse);
      expect(LocalNetworkPermission.isLocalAddress('2001:db8::1'), isFalse);
      expect(LocalNetworkPermission.isLocalAddress(''), isFalse);
    });

    test('is case insensitive', () {
      expect(LocalNetworkPermission.isLocalAddress('Matrix.LOCAL'), isTrue);
      expect(LocalNetworkPermission.isLocalAddress('MATRIX.ORG'), isFalse);
    });
  });
}
