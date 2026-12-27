/*
 * @flow strict
 * Copyright (C) 2026 MetaBrainz Foundation
 *
 * This file is part of MusicBrainz, the open internet music database,
 * and is licensed under the GPL version 2, or (at your option) any
 * later version: http://www.gnu.org/licenses/gpl-2.0.txt
 */

import test from 'tape';

import isValidTime, {is12hTime} from '../../edit/utility/isValidTime.js';

test('isValidTime', function (t) {
  t.plan(8);

  t.ok(
    isValidTime(''),
    'null "time" is valid',
  );

  t.ok(
    isValidTime('11:11'),
    'HH:MM time is valid',
  );

  t.ok(
    isValidTime(' 11:11   '),
    'HH:MM time is valid if surrounded by spaces',
  );

  t.ok(
    !isValidTime('eight am'),
    'Non-number "time" is invalid',
  );

  t.ok(
    !isValidTime('1:11'),
    'Time with just H:MM is invalid',
  );

  t.ok(
    !isValidTime('11:1'),
    'Time with just HH:M is invalid',
  );

  t.ok(
    !isValidTime('26:26'),
    'Time with nonsensical HH is invalid',
  );

  t.ok(
    !isValidTime('08:75'),
    'Time with nonsensical MM is invalid',
  );
});

test('is12hTime', function (t) {
  t.plan(9);

  t.ok(
    is12hTime('7:30'),
    'Single-digit H:MM time matches',
  );

  t.ok(
    is12hTime(' 8:15  '),
    'Single-digit H:MM time with spaces matches',
  );

  t.ok(
    is12hTime('8:15 pm'),
    'H:MM pm time matches',
  );

  t.ok(
    is12hTime('08:15AM'),
    'HH:MM AM time without space matches',
  );

  t.ok(
    is12hTime('12:30 PM'),
    '12:MM PM time matches',
  );

  t.ok(
    !is12hTime(''),
    'Empty string does not match',
  );

  t.ok(
    !is12hTime('fidhfh'),
    'Non-time text does not match',
  );

  t.ok(
    !is12hTime('7:66'),
    'Invalid minutes do not match',
  );

  t.ok(
    !is12hTime('13:00 pm'),
    '24h hour with am/pm does not match',
  );
});
