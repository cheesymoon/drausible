// Sole owner of persisted config: servers + sites go in one shared_preferences
// document, API keys go in secure storage keyed per server.

import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../backup/backup_codec.dart';
import '../models/server.dart';
import '../models/site.dart';

const int _schemaVersion = 1;
const String _configKey = 'config_v1';

/// Immutable snapshot of the loaded config.
class ConfigState {
  const ConfigState({this.servers = const <Server>[], this.sites = const <Site>[]});

  static const ConfigState empty = ConfigState();

  final List<Server> servers;
  final List<Site> sites;
}

/// Minimal secure key/value interface so tests can fake it. flutter_secure_storage
/// has no official mock and hits a platform channel.
abstract class KeyStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SecureKeyStore implements KeyStore {
  SecureKeyStore([FlutterSecureStorage? storage]) : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

String _apiKeyKey(String serverId) => 'apikey_$serverId';

class ConfigRepository {
  ConfigRepository({required SharedPreferences prefs, required KeyStore keyStore})
    : _prefs = prefs,
      _keyStore = keyStore,
      _state = _readState(prefs);

  final SharedPreferences _prefs;
  final KeyStore _keyStore;
  ConfigState _state;

  ConfigState get state => _state;

  static ConfigState _readState(SharedPreferences prefs) {
    final String? raw = prefs.getString(_configKey);
    if (raw == null) return ConfigState.empty;
    final Map<String, dynamic> json = jsonDecode(raw) as Map<String, dynamic>;
    final List<dynamic> serversJson = json['servers'] as List<dynamic>? ?? <dynamic>[];
    final List<dynamic> sitesJson = json['sites'] as List<dynamic>? ?? <dynamic>[];
    return ConfigState(
      servers: <Server>[for (final dynamic s in serversJson) Server.fromJson(s as Map<String, dynamic>)],
      sites: <Site>[for (final dynamic s in sitesJson) Site.fromJson(s as Map<String, dynamic>)],
    );
  }

  // An import takes many awaits, and a version probe can finish in the
  // middle of it. Those two wait for each other, so the probe never writes
  // back the servers the import is replacing.
  Future<void> _lastWrite = Future<void>.value();

  Future<T> _inTurn<T>(Future<T> Function() write) {
    final Future<T> result = _lastWrite.then((_) => write());
    _lastWrite = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> _persist() async {
    await _persistState(_state);
  }

  Future<void> _persistState(ConfigState state) async {
    final Map<String, dynamic> json = <String, dynamic>{
      'schemaVersion': _schemaVersion,
      'servers': <dynamic>[for (final Server s in state.servers) s.toJson()],
      'sites': <dynamic>[for (final Site s in state.sites) s.toJson()],
    };
    await _prefs.setString(_configKey, jsonEncode(json));
  }

  Future<ConfigState> addServer(Server server, String apiKey) async {
    await _keyStore.write(_apiKeyKey(server.id), apiKey);
    _state = ConfigState(servers: <Server>[..._state.servers, server], sites: _state.sites);
    await _persist();
    return _state;
  }

  /// apiKey left null keeps the server's existing key.
  Future<ConfigState> updateServer(Server server, {String? apiKey}) async {
    if (apiKey != null) {
      await _keyStore.write(_apiKeyKey(server.id), apiKey);
    }
    _state = ConfigState(
      servers: <Server>[for (final Server s in _state.servers) s.id == server.id ? server : s],
      sites: _state.sites,
    );
    await _persist();
    return _state;
  }

  /// Changes the detected API version and nothing else, on the record as it
  /// stands here. A background probe holding an older copy would otherwise
  /// write back whatever the user changed meanwhile, a forgotten certificate
  /// included.
  Future<ConfigState> setApiVersion(String serverId, ApiVersion version) {
    return _inTurn(() async {
      _state = ConfigState(
        servers: <Server>[
          for (final Server s in _state.servers) s.id == serverId ? s.copyWith(apiVersion: version) : s,
        ],
        sites: _state.sites,
      );
      await _persist();
      return _state;
    });
  }

  Future<ConfigState> deleteServer(String id) async {
    await _keyStore.delete(_apiKeyKey(id));
    _state = ConfigState(
      servers: <Server>[
        for (final Server s in _state.servers)
          if (s.id != id) s,
      ],
      sites: <Site>[
        for (final Site s in _state.sites)
          if (s.serverId != id) s,
      ],
    );
    await _persist();
    return _state;
  }

  Future<ConfigState> addSite(Site site) async {
    _state = ConfigState(servers: _state.servers, sites: <Site>[..._state.sites, site]);
    await _persist();
    return _state;
  }

  Future<ConfigState> updateSite(Site site) async {
    _state = ConfigState(
      servers: _state.servers,
      sites: <Site>[for (final Site s in _state.sites) s.id == site.id ? site : s],
    );
    await _persist();
    return _state;
  }

  Future<ConfigState> deleteSite(String id) async {
    _state = ConfigState(
      servers: _state.servers,
      sites: <Site>[
        for (final Site s in _state.sites)
          if (s.id != id) s,
      ],
    );
    await _persist();
    return _state;
  }

  Future<String?> getApiKey(String serverId) => _keyStore.read(_apiKeyKey(serverId));

  Future<BackupPayload> exportAll() async {
    final Map<String, String> apiKeys = <String, String>{};
    for (final Server server in _state.servers) {
      final String? apiKey = await _keyStore.read(_apiKeyKey(server.id));
      if (apiKey != null) {
        apiKeys[server.id] = apiKey;
      }
    }
    return BackupPayload(servers: _state.servers, sites: _state.sites, apiKeys: apiKeys);
  }

  Future<ConfigState> replaceAll(BackupPayload payload) => _inTurn(() => _replaceAll(payload));

  Future<ConfigState> _replaceAll(BackupPayload payload) async {
    final Set<String> incomingServerIds = <String>{for (final Server server in payload.servers) server.id};
    final Map<String, String> incomingApiKeys = <String, String>{
      for (final MapEntry<String, String> entry in payload.apiKeys.entries)
        if (incomingServerIds.contains(entry.key)) entry.key: entry.value,
    };
    final Set<String> touchedServerIds = <String>{
      for (final Server server in _state.servers) server.id,
      ...incomingServerIds,
    };
    final Map<String, String?> previousApiKeys = <String, String?>{};
    for (final String serverId in touchedServerIds) {
      previousApiKeys[serverId] = await _keyStore.read(_apiKeyKey(serverId));
    }

    try {
      for (final MapEntry<String, String> entry in incomingApiKeys.entries) {
        await _keyStore.write(_apiKeyKey(entry.key), entry.value);
      }

      for (final String serverId in touchedServerIds) {
        if (!incomingApiKeys.containsKey(serverId)) {
          await _keyStore.delete(_apiKeyKey(serverId));
        }
      }

      final ConfigState nextState = ConfigState(servers: payload.servers, sites: payload.sites);
      await _persistState(nextState);

      _state = nextState;
      return _state;
    } on Object {
      await _restoreApiKeys(previousApiKeys);
      rethrow;
    }
  }

  Future<void> _restoreApiKeys(Map<String, String?> apiKeys) async {
    for (final MapEntry<String, String?> entry in apiKeys.entries) {
      final String key = _apiKeyKey(entry.key);
      final String? value = entry.value;
      if (value == null) {
        await _keyStore.delete(key);
      } else {
        await _keyStore.write(key, value);
      }
    }
  }
}
