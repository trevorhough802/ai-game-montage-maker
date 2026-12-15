import 'package:flutter_test/flutter_test.dart';
import 'package:montage_maker/core/app_state.dart';

Json _project() => {
      'media': <dynamic>[],
      'timeline': <dynamic>[
        {'id': 'c1', 'media_id': 'v1', 'in_s': 0.0, 'out_s': 4.0, 'speed': 1.0},
      ],
      'blur_regions': <dynamic>[],
    };

void main() {
  test('undo drops a selection that no longer exists', () {
    final s = AppState()..project = _project();
    s.selectClip('c1');
    s.addMomentAsClip({'media_id': 'v1', 'start_s': 10, 'end_s': 12, 'id': 'm1', 'title': 'Elim', 'score': 10});
    s.selectClip('c2');
    final blur = s.addBlur(mediaId: 'v1', start: 0, end: 1, rect: {'x': 0, 'y': 0, 'w': 0.1, 'h': 0.1});
    expect(s.selectedBlurId, blur);

    s.undo(); // removes the blur
    expect(s.selectedBlurId, isNull);
    s.undo(); // removes clip c2
    expect(s.selectedClipId, 'c1');
    s.redo();
    expect(s.timeline.length, 2);
    expect(s.selectedClipId, 'c1');
  });

  test('timeline duration ignores bad speed and reversed clips', () {
    final s = AppState()
      ..project = {
        'timeline': <dynamic>[
          {'id': 'c1', 'in_s': 0, 'out_s': 4, 'speed': 2},
          {'id': 'c2', 'in_s': 0, 'out_s': 1, 'speed': 0},
          {'id': 'c3', 'in_s': 5, 'out_s': 3},
        ],
      };
    expect(s.timelineDuration, closeTo(2 + 100, 1e-9));
  });

  test('reordering keeps the same clip selected', () {
    final s = AppState()
      ..project = {
        'timeline': <dynamic>[
          {'id': 'c1', 'title': 'A', 'in_s': 0, 'out_s': 1},
          {'id': 'c2', 'title': 'B', 'in_s': 0, 'out_s': 1},
          {'id': 'c3', 'title': 'C', 'in_s': 0, 'out_s': 1},
        ],
        'blur_regions': <dynamic>[],
      };
    s.selectClip('c3');
    s.reorderClip(2, 0); // move C to the front
    expect(s.timeline.map((c) => c['title']), ['C', 'A', 'B']);
    final selected = s.timeline.firstWhere((c) => c['id'] == s.selectedClipId);
    expect(selected['title'], 'C');
  });

  test('moment clips stay inside the footage and get unique ids', () {
    final s = AppState()
      ..project = {
        'media': <dynamic>[
          {'id': 'v1', 'info': {'duration_s': 30.0}},
        ],
        'timeline': <dynamic>[
          {'id': 'c2', 'media_id': 'v1', 'in_s': 0, 'out_s': 1},
        ],
        'blur_regions': <dynamic>[],
      };
    s.addMomentAsClip({'media_id': 'v1', 'start_s': 27, 'end_s': 29, 'id': 'm1', 'title': 'Elim', 'score': 5});
    final clip = s.timeline.last;
    expect(clip['id'], isNot('c2'));
    expect(clip['out_s'], 30.0);
    expect(clip['in_s'], 23);
  });

  test('removing a clip selects its neighbour and keeps other selections', () {
    Json three() => {
          'timeline': <dynamic>[
            {'id': 'c1', 'title': 'A', 'in_s': 0, 'out_s': 1},
            {'id': 'c2', 'title': 'B', 'in_s': 0, 'out_s': 1},
            {'id': 'c3', 'title': 'C', 'in_s': 0, 'out_s': 1},
          ],
          'blur_regions': <dynamic>[],
        };
    String selectedTitle(AppState s) => s.timeline.firstWhere((c) => c['id'] == s.selectedClipId)['title'] as String;

    final s = AppState()..project = three();
    s.selectClip('c2');
    s.removeClip('c2');
    expect(selectedTitle(s), 'C');
    s.removeClip(s.selectedClipId!); // removing the last clip selects the new last
    expect(selectedTitle(s), 'A');

    final t = AppState()..project = three();
    t.selectClip('c3');
    t.removeClip('c1'); // C is renumbered to c2 but stays selected
    expect(selectedTitle(t), 'C');
  });

  test('typed trims keep start before end and inside the footage', () {
    final s = AppState()
      ..project = {
        'media': <dynamic>[
          {'id': 'v1', 'info': {'duration_s': 30.0}},
        ],
        'timeline': <dynamic>[
          {'id': 'c1', 'media_id': 'v1', 'in_s': 2.0, 'out_s': 6.0, 'speed': 1.0},
        ],
        'blur_regions': <dynamic>[],
      };
    Json clip() => s.timeline.first;

    s.updateClip('c1', {'in_s': 9.0}); // start typed past the end
    expect(clip()['in_s'], closeTo(5.9, 1e-9));
    expect(clip()['out_s'], 6.0);

    s.updateClip('c1', {'out_s': 1.0}); // end typed before the start
    expect(clip()['out_s'], closeTo(6.0, 1e-9));

    s.updateClip('c1', {'out_s': 99.0}); // past the end of the footage
    expect(clip()['out_s'], 30.0);

    s.updateClip('c1', {'in_s': -3.0});
    expect(clip()['in_s'], 0.0);

    s.updateClip('c1', {'in_s': double.nan});
    expect(clip()['in_s'], 0.0);
  });
}
