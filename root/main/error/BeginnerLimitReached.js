/*
 * @flow strict
 * Copyright (C) 2026 MetaBrainz Foundation
 *
 * This file is part of MusicBrainz, the open internet music database,
 * and is licensed under the GPL version 2, or (at your option) any
 * later version: http://www.gnu.org/licenses/gpl-2.0.txt
 */

import ErrorLayout from './ErrorLayout.js';

type BeginnerLimitKindT = 'cover_art' | 'edit' | 'release';

component BeginnerLimitReached(kind: BeginnerLimitKindT, message: string) {
  const title = match (kind) {
    'cover_art' => l('Cover art limit reached'),
    'release' => l('Release limit reached'),
    'edit' => l('Edit limit reached'),
  };

  return (
    <ErrorLayout title={title}>
      <p dangerouslySetInnerHTML={{__html: message}} />
    </ErrorLayout>
  );
}

export default BeginnerLimitReached;
