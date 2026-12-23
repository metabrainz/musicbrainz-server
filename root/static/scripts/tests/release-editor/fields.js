/*
 * Copyright (C) 2014 MetaBrainz Foundation
 *
 * This file is part of MusicBrainz, the open internet music database,
 * and is licensed under the GPL version 2, or (at your option) any
 * later version: http://www.gnu.org/licenses/gpl-2.0.txt
 */

import $ from 'jquery';
import ko from 'knockout';
import test from 'tape';

import '../../common/MB/Control/Autocomplete.js';

import {
  RELEASE_STATUS_PSEUDORELEASE,
} from '../../../../constants.js';
import {last} from '../../common/utility/arrays.js';
import fields from '../../release-editor/fields.js';

import * as common from './common.js';

function fieldTest(name, callback) {
  test(name, function (t) {
    callback(t, common.setupReleaseAdd());
  });
}

fieldTest((
  'release group types being preserved after editing the name'
), function (t, release) {
  t.plan(2);

  const releaseGroup = release.releaseGroup;
  releaseGroup().typeID(3);
  releaseGroup().secondaryTypeIDs([1, 3, 5]);

  const $autocomplete = $('<input/>').val('foo');

  ko.applyBindingsToNode($autocomplete[0], {
    autocomplete: {
      currentSelection: releaseGroup,
      entity: 'release-group',
      entityConstructor: fields.ReleaseGroup,
    },
  });

  $autocomplete.val('bar').trigger('input');

  t.equal(releaseGroup().typeID(), 3, 'primary type is preserved');
  t.deepEqual(
    releaseGroup().secondaryTypeIDs(),
    [1, 3, 5],
    'secondary types are preserved',
  );

  $autocomplete.entitylookup('destroy');
});

fieldTest((
  'mediums having their "loaded" observable set correctly'
), function (t, release) {
  t.plan(6);

  const mediums = release.mediums;

  mediums([
    new fields.Medium({tracks: []}, release),
    new fields.Medium({tracks: [{}]}, release),
    new fields.Medium({id: 1, tracks: []}, release),
    new fields.Medium({originalID: 1, tracks: []}, release),
    new fields.Medium({id: 1, tracks: [{}]}, release),
    new fields.Medium({originalID: 1, tracks: [{}]}, release),
  ]);

  t.equal(
    mediums()[0].loaded(),
    true,
    'medium without id or tracks is considered loaded',
  );
  t.equal(
    mediums()[1].loaded(),
    true,
    'medium without id but with tracks is considered loaded',
  );
  t.equal(
    mediums()[2].loaded(),
    false,
    'medium with id but without tracks is considered not loaded',
  );
  t.equal(
    mediums()[3].loaded(),
    false,
    'medium with originalID but without tracks is considered not loaded',
  );
  t.equal(
    mediums()[4].loaded(),
    true,
    'medium with id and with tracks is considered loaded',
  );
  t.equal(
    mediums()[5].loaded(),
    true,
    'medium with originalID and with tracks is considered loaded',
  );
});

fieldTest((
  'loading a medium doesn’t overwrite its original edit data'
), function (t, release) {
  t.plan(11);

  const medium = new fields.Medium({
    format_id: 1,
    id: 123,
    name: 'foo',
    position: 1,
    tracks: [],
  }, release);

  release.mediums([medium]);

  medium.position(2);
  medium.formatID(2);
  medium.name('bar');

  t.ok(!medium.loaded(), 'medium is not loaded');

  let original = medium.original();

  t.equal(original.position, 1, 'original position is 1');
  t.equal(original.format_id, 1, 'original format_id is 1');
  t.equal(original.name, 'foo', 'original name is foo');

  medium.tracksLoaded({
    tracks: [{length: 12345, name: '~fooo~', position: 1}],
  });

  t.ok(medium.loaded(), 'medium is loaded');

  original = medium.original();

  t.equal(original.position, 1, 'original position is still 1');
  t.equal(original.format_id, 1, 'original format_id is still 1');
  t.equal(original.name, 'foo', 'original name is still foo');

  const loadedTrack = original.tracklist[0];

  t.equal(loadedTrack.position, 1, 'loaded track position is 1');
  t.equal(loadedTrack.name, '~fooo~', 'loaded track name is ~foooo~');
  t.equal(loadedTrack.length, 12345, 'loaded track length is 12345');
});

fieldTest((
  'data tracks are appended with a correct position if there’s a pregap (MBS-8013)'
), function (t, release) {
  t.plan(1);

  const medium = new fields.Medium({tracks: []}, release);
  medium.hasPregap(true);
  medium.hasDataTracks(true);

  t.equal(medium.tracks()[1].position(), 1);
});

fieldTest((
  'tracks are set correctly when the cdtoc is changed'
), function (t, release) {
  t.plan(7);

  function lengthsAndPositions() {
    return medium.tracks().map(function (t) {
      return {length: t.length(), position: t.position()};
    });
  }

  const toc1 = '1 7 171327 150 22179 49905 69318 96240 121186 143398';
  const toc2 = '1 5 180562 150 28552 55959 88371 125305';

  const tocData1 = [
    {length: 294000, position: 1},
    {length: 370000, position: 2},
    {length: 259000, position: 3},
    {length: 359000, position: 4},
    {length: 333000, position: 5},
    {length: 296000, position: 6},
    {length: 372000, position: 7},
  ];

  const tocData2 = [
    {length: 379000, position: 1},
    {length: 365000, position: 2},
    {length: 432000, position: 3},
    {length: 492000, position: 4},
    {length: 737000, position: 5},
  ];

  const medium = new fields.Medium({tracks: []}, release);

  // 7 tracks added
  medium.toc(toc1);
  t.deepEqual(lengthsAndPositions(), tocData1);

  // 2 tracks removed, lengths are changed
  medium.toc(toc2);
  t.deepEqual(lengthsAndPositions(), tocData2);

  // 2 tracks added, pregap doesn't affect positions
  medium.hasPregap(true);
  medium.toc(toc1);
  t.deepEqual(
    lengthsAndPositions(),
    Array.prototype.concat(
      {length: undefined, position: 0},
      tocData1,
    ),
  );

  // 2 tracks removed, data tracks left at end
  medium.hasDataTracks(true);
  medium.toc(toc2);
  t.deepEqual(
    lengthsAndPositions(),
    Array.prototype.concat(
      {length: undefined, position: 0},
      tocData2,
      {length: undefined, position: 6},
    ),
  );
  t.ok(last(medium.tracks()).isDataTrack());

  // 2 tracks added, data tracks left at end
  medium.toc(toc1);
  t.deepEqual(
    lengthsAndPositions(),
    Array.prototype.concat(
      {length: undefined, position: 0},
      tocData1,
      {length: undefined, position: 8},
    ),
  );
  t.ok(last(medium.tracks()).isDataTrack());
});

fieldTest((
  'track times entered as integers are converted into HH:MM:SS'
), function (t, release) {
  t.plan(11);

  const medium = new fields.Medium({tracks: [{}]}, release);

  const tests = [
    {input: '5', output: '0:05'},
    {input: '69', output: '1:09'},
    {input: '174', output: '2:54'},
    {input: '6000', output: '1:00:00'},
    {input: '7400', output: '1:14:00'},
    {input: '7482', output: '2:04:42'},
    {input: '10000', output: '1:00:00'},
    {input: '96900', output: '26:55:00'},
    {input: '160000', output: '16:00:00'},
    {input: '166000', output: '46:06:40'},
    {input: '3723494', output: '1034:18:14'},
  ];

  tests.forEach(({input, output}) => {
    medium.tracks()[0].formattedLengthChanged(input);
    t.equal(
      medium.tracks()[0].formattedLength(),
      output,
      'length ' + input + ' is formatted as ' + output,
    );
  });
});

fieldTest((
  'discouraged pseudo-release data triggers a warning'
), function (t, release) {
  t.plan(12);

  t.notOk(
    release.hasDiscouragedPseudoReleaseData(),
    'normal empty release does not warn',
  );

  release.statusID(RELEASE_STATUS_PSEUDORELEASE);

  t.notOk(
    release.hasDiscouragedPseudoReleaseData(),
    'empty pseudo-release does not warn',
  );

  release.barcode.value('036000291452');

  t.ok(
    release.hasDiscouragedPseudoReleaseData(),
    'pseudo-release with a barcode warns',
  );

  release.barcode.value(null);

  t.notOk(
    release.hasDiscouragedPseudoReleaseData(),
    'warning disappears after clearing the barcode',
  );

  release.barcode.none(true);

  t.ok(
    release.hasDiscouragedPseudoReleaseData(),
    'explicitly setting no barcode warns',
  );

  release.barcode.none(false);

  t.notOk(
    release.hasDiscouragedPseudoReleaseData(),
    'unsetting the no-barcode option removes the warning',
  );

  release.packagingID(1);

  t.ok(
    release.hasDiscouragedPseudoReleaseData(),
    'pseudo-release with packaging warns',
  );

  release.packagingID(null);

  t.notOk(
    release.hasDiscouragedPseudoReleaseData(),
    'warning disappears after clearing packaging',
  );

  release.events()[0].countryID(107);

  t.ok(
    release.hasDiscouragedPseudoReleaseData(),
    'pseudo-release with a release event warns',
  );

  release.events()[0].countryID(null);

  t.notOk(
    release.hasDiscouragedPseudoReleaseData(),
    'warning disappears after clearing the release event',
  );

  release.labels()[0].catalogNumber('TEST-001');

  t.ok(
    release.hasDiscouragedPseudoReleaseData(),
    'pseudo-release with a label or catalog number warns',
  );

  release.statusID(1);

  t.notOk(
    release.hasDiscouragedPseudoReleaseData(),
    'the same data does not warn for an official release',
  );
});
