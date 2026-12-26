final _runs = RegExp(r'\d+|\D+');

/// Orders names the way people count: "Chapter 2" before "Chapter 10".
int naturalCompare(String a, String b) {
  final x = _runs.allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
  final y = _runs.allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final n = BigInt.tryParse(x[i]), m = BigInt.tryParse(y[i]);
    final c = n != null && m != null ? n.compareTo(m) : x[i].compareTo(y[i]);
    if (c != 0) return c;
  }
  final c = x.length.compareTo(y.length);
  return c != 0 ? c : a.compareTo(b);
}
