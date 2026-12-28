/// Drops a search response when a newer keystroke already started another one.
class SearchRequestGate {
  int _seq = 0;

  int begin() => ++_seq;

  bool isCurrent(int seq) => seq == _seq;

  int get current => _seq;
}
