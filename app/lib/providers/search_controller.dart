import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/log_model.dart';
import '../models/search_model.dart';
import '../src/rust/api.dart' as rust;
import 'ui_controller.dart';
import 'ui_settings_provider.dart';

/// Tests replace this intent boundary, never a native opaque handle.
abstract interface class SearchBackend {
  Future<SearchSession> start(String query, SearchConfiguration options);
}

abstract interface class SearchSession {
  rust.SearchSnapshotInfo get snapshotInfo;
  Future<rust.SearchProgress> poll();
  Future<rust.SearchHit?> match(int index);
  Future<rust.SearchSeekReply> seek(
    SearchReadingPosition position, {
    required bool backwards,
  });
  Future<rust.SearchRecordView?> record(int id, {int? focusIndex});
  Future<void> cancel();
}

final searchBackendProvider = Provider<SearchBackend>(
  (ref) => _NativeSearchBackend(ref.read(uiControllerProvider.notifier)),
);

class _NativeSearchBackend implements SearchBackend {
  final UiController controller;
  _NativeSearchBackend(this.controller);

  @override
  Future<SearchSession> start(String query, SearchConfiguration options) async {
    final pending = controller.startSearch(query, options.toRust());
    final reply = await pending;
    if (reply.error != null) throw reply.error!;
    return _NativeSearchSession(reply.search!, reply.snapshot!);
  }
}

class _NativeSearchSession implements SearchSession {
  final rust.SearchHandle handle;
  @override
  final rust.SearchSnapshotInfo snapshotInfo;
  _NativeSearchSession(this.handle, this.snapshotInfo);

  @override
  Future<rust.SearchProgress> poll() => rust.pollSearch(search: handle);
  @override
  Future<rust.SearchHit?> match(int index) async {
    final reply = await rust.searchMatch(search: handle, index: index);
    if (reply.error != null) throw reply.error!;
    return reply.hit;
  }

  @override
  Future<rust.SearchSeekReply> seek(
    SearchReadingPosition position, {
    required bool backwards,
  }) async {
    final reply = await rust.searchSeek(
      search: handle,
      recordId: position.recordId,
      offset: position.offset,
      backwards: backwards,
    );
    if (reply.error != null) throw reply.error!;
    return reply;
  }

  @override
  Future<rust.SearchRecordView?> record(int id, {int? focusIndex}) async {
    final reply = await rust.searchRecord(
      search: handle,
      recordId: id,
      focusIndex: focusIndex,
    );
    if (reply.error != null) throw reply.error!;
    return reply.record;
  }

  @override
  Future<void> cancel() => rust.cancelSearch(search: handle);
}

final searchControllerProvider =
    NotifierProvider<SearchController, SearchState>(SearchController.new);

class SearchController extends Notifier<SearchState> {
  SearchSession? _session;
  Timer? _timer;
  Timer? _refreshTimer;
  bool _refreshNeeded = false;
  bool _refreshing = false;
  bool _disposed = false;
  int _generation = 0;
  int _navigation = 0;
  int? _requestedIndex;
  SearchReadingPosition? Function()? _positionReader;
  bool _useReadingPosition = true;
  int _readingRevision = 0;
  ({SearchReadingPosition position, int direction})? _pendingSeek;
  bool _pendingNavigation = false;
  int _submission = 0;
  int _lifecycle = 0;
  int _acceptedSubmission = 0;
  int? _pollingGeneration;
  int? _snapshotFirst;
  int? _snapshotLast;
  LogEntry? _snapshotPending;
  rust.SearchSnapshotInfo? _snapshotInfo;
  bool _snapshotReady = false;
  Completer<void>? _snapshotWaiter;
  final _views = <(int, int?), rust.SearchRecordView?>{};
  final _requests = <(int, int?), Future<rust.SearchRecordView?>>{};

  @override
  SearchState build() {
    ref.listen(uiControllerProvider, (previous, next) {
      if (_session == null) return;
      if (!_snapshotReady) {
        if (next.sequence >= _snapshotInfo!.sequence) _armSnapshot(next.logs);
        return;
      }
      final changed =
          previous != null &&
          _recordsChanged(
            previous.logs,
            next.logs,
            first: _snapshotFirst,
            last: _snapshotLast,
            pending: _snapshotPending,
            showSent: state.options!.showSent,
          );
      if (state.visible &&
          (changed || _hasNewRecords(showSent: state.options!.showSent))) {
        final hit = state.selectedHit;
        if (hit != null &&
            (!identical(
              previous?.logs.entryForId(hit.recordId),
              next.logs.entryForId(hit.recordId),
            ))) {
          state = state.copyWith(clearSelection: true);
        }
        _scheduleRefresh();
      } else if (changed) {
        invalidate();
      }
    });
    ref.onDispose(() {
      _disposed = true;
      _generation++;
      _releaseSnapshotWaiter();
      _timer?.cancel();
      _refreshTimer?.cancel();
      final session = _session;
      if (session != null) unawaited(session.cancel());
      _session = null;
      _views.clear();
      _requests.clear();
    });
    return const SearchState();
  }

  SearchConfiguration get currentOptions {
    final settings = ref.read(uiSettingsProvider);
    return SearchConfiguration(
      hex: settings.hexDisplay,
      caseSensitive: state.caseSensitive,
      showSent: settings.showSent,
      stripAnsi: settings.enableAnsi,
    );
  }

  void setPositionReader(SearchReadingPosition? Function()? reader) {
    _positionReader = reader;
  }

  void userScrolled() {
    _navigation++;
    _readingRevision++;
    _useReadingPosition = true;
    _pendingSeek = null;
    _pendingNavigation = false;
    _requestedIndex = null;
  }

  SearchReadingPosition _readingPosition(int direction) =>
      _positionReader?.call() ??
      (
        recordId: direction < 0 ? 0xFFFFFFFFFFFFFFFF : 0,
        offset: direction < 0 ? 0x7FFFFFFFFFFFFFFF : 0,
      );

  void open() {
    state = state.copyWith(visible: true);
    final options = state.options;
    if (_session != null &&
        (_refreshNeeded ||
            (options != null && _hasNewRecords(showSent: options.showSent)))) {
      _scheduleRefresh();
    }
  }

  void close() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    state = state.copyWith(visible: false);
  }

  void _scheduleRefresh() {
    _refreshNeeded = true;
    _refreshTimer ??= Timer(const Duration(milliseconds: 200), () {
      _refreshTimer = null;
      if (_disposed || !state.visible || _session == null) return;
      if (!state.complete || state.submitting || _refreshing) {
        _scheduleRefresh();
        return;
      }
      unawaited(_refresh());
    });
  }

  Future<void> _refresh() async {
    _refreshNeeded = false;
    final submission = ++_submission;
    _refreshing = true;
    state = state.copyWith(submitting: true);
    final generation = await _acceptSubmission(
      state.activeQuery!,
      state.options!,
      submission,
      _lifecycle,
      _readingPosition(1),
      1,
      _readingRevision,
      refresh: true,
    );
    if (generation != null) await _poll(generation);
    if (generation == null && !_disposed && submission == _submission) {
      _refreshing = false;
    }
  }

  void setDraft(String value) => state = state.copyWith(draft: value);
  void setCaseSensitive(bool value) =>
      state = state.copyWith(caseSensitive: value);

  Future<void> submit({int direction = 1}) async {
    if (state.draft.isEmpty) {
      clear();
      return;
    }
    final options = currentOptions;
    final sameSearch =
        _session != null &&
        !state.invalidated &&
        !state.dirty(options) &&
        !state.submitting;
    if (sameSearch &&
        !_refreshNeeded &&
        !_hasNewRecords(showSent: options.showSent)) {
      await navigate(direction);
      return;
    }
    final view = state.selectedView;
    final focus = view?.focusRange;
    final position =
        sameSearch && !_useReadingPosition && view != null && focus != null
        ? (
            recordId: view.recordId,
            offset: view.startOffset + focus.start + (direction > 0 ? 1 : 0),
          )
        : _readingPosition(direction);
    final query = state.draft;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _refreshNeeded = false;
    _refreshing = false;
    final submission = ++_submission;
    final lifecycle = _lifecycle;
    _timer?.cancel();
    state = state.copyWith(submitting: true, clearError: true, wrapped: false);
    // Native setup runs synchronously inside start, before this intent yields.
    // Fake backends may finish out of order; only accepted successes supersede.
    final generation = await _acceptSubmission(
      query,
      options,
      submission,
      lifecycle,
      position,
      direction,
      _readingRevision,
    );
    if (generation != null) await _poll(generation);
  }

  Future<int?> _acceptSubmission(
    String query,
    SearchConfiguration options,
    int submission,
    int lifecycle,
    SearchReadingPosition position,
    int direction,
    int readingRevision, {
    bool refresh = false,
  }) async {
    if (_disposed || lifecycle != _lifecycle) return null;
    try {
      final session = await ref
          .read(searchBackendProvider)
          .start(query, options);
      if (_disposed ||
          lifecycle != _lifecycle ||
          submission < _acceptedSubmission) {
        await session.cancel();
        return null;
      }
      _acceptedSubmission = submission;
      final old = _session;
      final generation = ++_generation;
      _releaseSnapshotWaiter();
      _snapshotInfo = session.snapshotInfo;
      _snapshotFirst = session.snapshotInfo.firstRecordId;
      _snapshotLast = session.snapshotInfo.lastRecordId;
      _snapshotPending = null;
      _snapshotReady = false;
      _session = session;
      _requestedIndex = null;
      if (!refresh) _useReadingPosition = true;
      _pendingNavigation = !refresh && readingRevision == _readingRevision;
      _pendingSeek = _pendingNavigation
          ? (position: position, direction: direction)
          : null;
      _navigation++;
      if (old != null) unawaited(old.cancel());
      _views.clear();
      _requests.clear();
      state = state.copyWith(
        activeQuery: query,
        options: options,
        submitting: refresh || (submission != _submission && state.submitting),
        complete: false,
        invalidated: false,
        total: refresh ? state.total : 0,
        clearError: submission == _submission,
        clearSelection: !refresh,
        generation: refresh ? state.generation : generation,
      );
      final projection = ref.read(uiControllerProvider);
      if (projection.sequence >= session.snapshotInfo.sequence) {
        _armSnapshot(projection.logs);
      } else {
        final waiter = Completer<void>();
        _snapshotWaiter = waiter;
        await waiter.future;
      }
      if (_disposed || generation != _generation || !_snapshotReady) {
        return null;
      }
      return generation;
    } catch (error) {
      if (_disposed || lifecycle != _lifecycle || submission != _submission) {
        return null;
      }
      state = state.copyWith(submitting: false, error: error);
      if (_session != null && !state.complete) {
        _timer = Timer(
          const Duration(milliseconds: 100),
          () => _poll(_generation),
        );
      } else if (_pendingNavigation) {
        await _resolveNavigation();
      }
      return null;
    }
  }

  Future<void> _poll(int generation) async {
    final session = _session;
    if (session == null ||
        _disposed ||
        generation != _generation ||
        !_snapshotReady) {
      return;
    }
    if (_pollingGeneration == generation) return;
    _pollingGeneration = generation;
    try {
      final progress = await session.poll();
      if (_disposed || generation != _generation) return;
      if (progress.error != null) throw progress.error!;
      if (progress.cancelled) {
        if (state.submitting) return;
        invalidate();
        return;
      }
      if (_refreshing) {
        if (progress.complete) {
          await _publishRefresh(session, generation, progress.totalMatches);
        }
      } else {
        state = state.copyWith(
          total: progress.totalMatches,
          complete: progress.complete,
        );
      }
      if (progress.complete) {
        _timer?.cancel();
        _timer = null;
      }
      if (_pendingNavigation) await _resolveNavigation();
      if (!_disposed && generation == _generation && !progress.complete) {
        _timer = Timer(
          const Duration(milliseconds: 100),
          () => _poll(generation),
        );
      }
    } catch (error) {
      if (!_disposed && generation == _generation) {
        _timer?.cancel();
        _timer = null;
        _refreshing = false;
        state = state.copyWith(error: error, complete: true, submitting: false);
      }
    } finally {
      if (_pollingGeneration == generation) _pollingGeneration = null;
    }
  }

  Future<void> _publishRefresh(
    SearchSession session,
    int generation,
    int total,
  ) async {
    final old = state.selectedView;
    final focus = old?.focusRange;
    rust.SearchHit? hit;
    rust.SearchRecordView? view;
    if (old != null && focus != null) {
      final offset = old.startOffset + focus.start;
      final reply = await session.seek((
        recordId: old.recordId,
        offset: offset,
      ), backwards: false);
      if (_disposed || generation != _generation || !_refreshing) return;
      final candidate = reply.hit;
      if (candidate != null &&
          !reply.wrapped &&
          candidate.recordId == old.recordId &&
          candidate.timestampMs == old.timestampMs) {
        final updated = await session.record(
          old.recordId,
          focusIndex: candidate.index,
        );
        if (_disposed || generation != _generation || !_refreshing) return;
        final range = updated?.focusRange;
        if (updated != null &&
            range != null &&
            updated.startOffset + range.start == offset &&
            identical(old, state.selectedView) &&
            _isCurrent(
              updated.recordId,
              updated.timestampMs,
              updated.sourceLength,
            )) {
          hit = candidate;
          view = updated;
        }
      }
    }
    if (_disposed || generation != _generation || !_refreshing) return;
    _refreshing = false;
    _useReadingPosition = _useReadingPosition || hit == null;
    _requestedIndex = _useReadingPosition ? null : hit?.index;
    state = state.copyWith(
      submitting: false,
      complete: true,
      total: total,
      generation: generation,
      selectedIndex: hit?.index,
      selectedHit: hit,
      selectedView: view,
      clearSelection: hit == null,
    );
    if (state.visible && _hasNewRecords(showSent: state.options!.showSent)) {
      _scheduleRefresh();
    }
  }

  Future<void> navigate(int direction) async {
    if (_session == null || state.invalidated || state.dirty(currentOptions)) {
      await submit(direction: direction);
      return;
    }
    if (state.submitting || !_snapshotReady) return;
    if (state.total == 0 && state.complete) return;
    _navigation++;
    _pendingNavigation = true;
    if (_useReadingPosition) {
      _pendingSeek = (
        position: _pendingSeek?.position ?? _readingPosition(direction),
        direction: direction,
      );
    } else {
      _requestedIndex =
          (_requestedIndex ?? state.selectedIndex ?? 0) + direction;
    }
    await _resolveNavigation();
  }

  Future<void> _resolveNavigation() async {
    final session = _session;
    if (session == null || !_snapshotReady || state.submitting) return;
    final generation = _generation;
    final navigation = _navigation;
    try {
      rust.SearchHit? hit;
      bool wrapped;
      int index;
      final seek = _pendingSeek;
      if (seek != null) {
        final reply = await session.seek(
          seek.position,
          backwards: seek.direction < 0,
        );
        if (_disposed ||
            generation != _generation ||
            navigation != _navigation) {
          return;
        }
        if (reply.pending) return;
        hit = reply.hit;
        if (hit == null) {
          _pendingNavigation = false;
          _pendingSeek = null;
          return;
        }
        index = hit.index;
        wrapped = reply.wrapped;
      } else {
        final raw = _requestedIndex!;
        if (!state.complete && (raw < 0 || raw >= state.total)) return;
        if (state.total == 0) {
          _pendingNavigation = false;
          return;
        }
        index = raw % state.total;
        wrapped = raw < 0 || raw >= state.total;
        hit = await session.match(index);
      }
      if (_disposed || generation != _generation || navigation != _navigation) {
        return;
      }
      if (hit == null ||
          !_isCurrent(hit.recordId, hit.timestampMs, hit.sourceLength)) {
        _discardStaleLookup();
        return;
      }
      _requestedIndex = index;
      _useReadingPosition = false;
      _pendingSeek = null;
      final view = await recordView(hit.recordId, focusIndex: index);
      if (_disposed || generation != _generation || navigation != _navigation) {
        return;
      }
      if (view == null) {
        _discardStaleLookup();
        return;
      }
      _pendingNavigation = false;
      state = state.copyWith(
        total: index >= state.total ? index + 1 : state.total,
        selectedIndex: index,
        selectedHit: hit,
        selectedView: view,
        wrapped: wrapped,
        navigation: navigation,
      );
    } catch (error) {
      if (!_disposed &&
          generation == _generation &&
          navigation == _navigation) {
        _pendingNavigation = false;
        state = state.copyWith(error: error);
      }
    }
  }

  Future<rust.SearchRecordView?> recordView(int id, {int? focusIndex}) {
    final key = (id, focusIndex);
    if (_views.containsKey(key)) {
      final value = _views.remove(key);
      if (value != null &&
          !_isCurrent(id, value.timestampMs, value.sourceLength)) {
        return Future.value();
      }
      _views[key] = value;
      return Future.value(value);
    }
    final existing = _requests[key];
    if (existing != null) return existing;
    final session = _session;
    if (session == null || state.invalidated || !_snapshotReady) {
      return Future.value();
    }
    final generation = _generation;
    if (_requests.length >= 48) {
      // Backpressure native lookups during rapid viewport movement.
      return _requests.values.first.then<rust.SearchRecordView?>((_) {
        if (_disposed || generation != _generation) return null;
        return recordView(id, focusIndex: focusIndex);
      });
    }
    final request = session
        .record(id, focusIndex: focusIndex)
        .then<rust.SearchRecordView?>(
          (view) {
            if (_disposed || generation != _generation) return null;
            if (view != null &&
                !_isCurrent(
                  view.recordId,
                  view.timestampMs,
                  view.sourceLength,
                )) {
              _discardStaleLookup();
              return null;
            }
            if (_views.length >= 48) _views.remove(_views.keys.first);
            _views[key] = view;
            return view;
          },
          onError: (Object error, StackTrace stack) {
            if (!_disposed && generation == _generation) {
              state = state.copyWith(error: error);
            }
            return null;
          },
        )
        .whenComplete(() {
          if (generation == _generation) _requests.remove(key);
        });
    // Both retained views and outstanding work are bounded by the lazy viewport.
    _requests[key] = request;
    return request;
  }

  void _discardStaleLookup() {
    if (!state.visible) {
      invalidate();
      return;
    }
    _pendingNavigation = false;
    _pendingSeek = null;
    _requestedIndex = null;
    _useReadingPosition = true;
    _scheduleRefresh();
  }

  bool _isCurrent(int id, int timestamp, int length) {
    final entry = ref.read(uiControllerProvider).logs.entryForId(id);
    return entry != null &&
        (_snapshotPending?.id != id || identical(entry, _snapshotPending)) &&
        entry.timestamp.millisecondsSinceEpoch == timestamp &&
        entry.data.length == length;
  }

  void _armSnapshot(LogState logs) {
    final info = _snapshotInfo!;
    bool contains(int id) => logs.entryForId(id) != null;

    final pending = info.pending;
    final stalePending =
        pending != null &&
        !_isCurrent(
          pending.recordId,
          pending.timestampMs,
          pending.sourceLength,
        );
    final stale =
        stalePending ||
        (_snapshotFirst != null && !contains(_snapshotFirst!)) ||
        (_snapshotLast != null && !contains(_snapshotLast!));
    if (stale && !state.visible) {
      invalidate();
      return;
    }
    if (pending != null && !stalePending) {
      _snapshotPending = logs.entryForId(pending.recordId);
    }
    _snapshotReady = true;
    _releaseSnapshotWaiter();
    if (state.visible &&
        (stale || _hasNewRecords(showSent: state.options!.showSent))) {
      _scheduleRefresh();
    }
  }

  void _releaseSnapshotWaiter() {
    final waiter = _snapshotWaiter;
    _snapshotWaiter = null;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
  }

  bool _hasNewRecords({required bool showSent}) {
    if (!_snapshotReady) return false;
    final last = _snapshotLast;
    final chunks = ref.read(uiControllerProvider).logs.chunks;
    for (final chunk in chunks.reversed) {
      if (chunk.isPending) {
        if (_snapshotPending == null) return true;
        continue;
      }
      if (last != null && chunk.lastId <= last) return false;
      final entries = showSent ? chunk.entries : chunk.rxEntries;
      if (entries.isNotEmpty) return last == null || entries.last.id > last;
    }
    return false;
  }

  static bool _recordsChanged(
    LogState previous,
    LogState next, {
    int? first,
    int? last,
    LogEntry? pending,
    required bool showSent,
  }) {
    if (identical(previous, next)) return false;
    // Reused blocks are cheap to skip; changed blocks only inspect snapshot entries.
    for (final old in previous.chunks) {
      if (old.isPending) {
        final entry = old.entries.first;
        if (!showSent && entry.type == LogEntryType.sent) continue;
        if (pending == null || !identical(entry, pending)) continue;
        if (!identical(entry, next.entryForId(entry.id))) return true;
        continue;
      }
      if (first == null ||
          last == null ||
          old.lastId < first ||
          old.firstId > last) {
        continue;
      }
      final index = LogChunk.insertionIndex(next.chunks, old.firstId);
      if (index < next.chunks.length && identical(old, next.chunks[index])) {
        continue;
      }
      for (final entry in old.entries) {
        if (entry.id < first ||
            entry.id > last ||
            (!showSent && entry.type == LogEntryType.sent)) {
          continue;
        }
        if (!identical(entry, next.entryForId(entry.id))) return true;
      }
    }
    return false;
  }

  void invalidate() {
    _cancel();
    state = state.copyWith(
      invalidated: true,
      submitting: false,
      complete: true,
      total: 0,
      clearSelection: true,
      generation: _generation,
    );
  }

  void clear() {
    _cancel();
    state = SearchState(
      visible: state.visible,
      draft: state.draft,
      caseSensitive: state.caseSensitive,
      generation: _generation,
    );
  }

  void _cancel() {
    _generation++;
    _submission++;
    _lifecycle++;
    _navigation++;
    _requestedIndex = null;
    _useReadingPosition = true;
    _pendingSeek = null;
    _pendingNavigation = false;
    _releaseSnapshotWaiter();
    _snapshotInfo = null;
    _snapshotReady = false;
    _timer?.cancel();
    _timer = null;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _refreshNeeded = false;
    _refreshing = false;
    final session = _session;
    _session = null;
    if (session != null) unawaited(session.cancel());
    _views.clear();
    _snapshotFirst = null;
    _snapshotLast = null;
    _snapshotPending = null;
    _requests.clear();
  }
}
