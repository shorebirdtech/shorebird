/// Whether [a] and [b] are on one origin: the same scheme, host and port.
///
/// `Uri.parse` lowercases the scheme and host and fills in default ports, so
/// differently spelled URLs for one origin compare equal.
bool isSameOrigin(Uri a, Uri b) =>
    a.scheme == b.scheme && a.host == b.host && a.port == b.port;
