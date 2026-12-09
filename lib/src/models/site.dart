// A tracked site on a Plausible server.

class Site {
  Site({
    required this.id,
    required this.serverId,
    required this.domain,
    this.displayName,
    this.properties = const <String>[],
  });

  final String id;
  final String serverId;
  final String domain;
  final String? displayName;

  /// Custom property names, typed in by hand. A server can't list them for an
  /// API key, so the Properties tab only knows the ones given here.
  final List<String> properties;

  Site copyWith({List<String>? properties}) => Site(
    id: id,
    serverId: serverId,
    domain: domain,
    displayName: displayName,
    properties: properties ?? this.properties,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'serverId': serverId,
    'domain': domain,
    'displayName': displayName,
    'properties': properties,
  };

  factory Site.fromJson(Map<String, dynamic> json) {
    return Site(
      id: json['id'] as String,
      serverId: json['serverId'] as String,
      domain: json['domain'] as String,
      displayName: json['displayName'] as String?,
      // Missing from sites saved, or backed up, before there were any.
      properties: <String>[...?(json['properties'] as List<dynamic>?)?.cast<String>()],
    );
  }
}
