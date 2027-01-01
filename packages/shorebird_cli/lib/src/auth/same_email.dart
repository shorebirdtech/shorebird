/// Whether [a] and [b] are the same user's email. The case of an email does
/// not tell two users apart, as on the server.
bool isSameEmail(String a, String b) => a.toLowerCase() == b.toLowerCase();
