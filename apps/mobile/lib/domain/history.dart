/// Bounded undo history.
class History<T> {
  History(this._present, {this.limit = 100});

  final int limit;
  T _present;
  final List<T> _past = [];
  final List<T> _future = [];

  T get present => _present;
  bool get canUndo => _past.isNotEmpty;
  bool get canRedo => _future.isNotEmpty;

  void push(T value) {
    _past.add(_present);
    if (_past.length > limit) _past.removeAt(0);
    _future.clear();
    _present = value;
  }

  void undo() {
    if (!canUndo) return;
    _future.add(_present);
    _present = _past.removeLast();
  }

  void redo() {
    if (!canRedo) return;
    _past.add(_present);
    _present = _future.removeLast();
  }
}
