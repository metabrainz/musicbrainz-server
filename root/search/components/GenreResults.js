/*
 * @flow strict
 * Copyright (C) 2026 MetaBrainz Foundation
 *
 * This file is part of MusicBrainz, the open internet music database,
 * and is licensed under the GPL version 2, or (at your option) any
 * later version: http://www.gnu.org/licenses/gpl-2.0.txt
 */

import * as React from 'react';

import {SanitizedCatalystContext} from '../../context.mjs';
import DescriptiveLink
  from '../../static/scripts/common/components/DescriptiveLink.js';
import {isRelationshipEditor}
  from '../../static/scripts/common/utility/privileges.js';
import loopParity from '../../utility/loopParity.js';
import type {ResultsPropsT, SearchResultT} from '../types.js';

import PaginatedSearchResults from './PaginatedSearchResults.js';
import ResultsLayout from './ResultsLayout.js';

function buildResult(
  result: SearchResultT<GenreT>,
  index: number,
) {
  const genre = result.entity;
  const score = result.score;

  return (
    <tr className={loopParity(index)} data-score={score} key={genre.id}>
      <td>
        <DescriptiveLink entity={genre} />
      </td>
    </tr>
  );
}

component GenreResults(...{
  form,
  lastUpdated,
  pager,
  query,
  results,
  uncappedTotalHits,
}: ResultsPropsT<GenreT>) {
  const $c = React.useContext(SanitizedCatalystContext);
  return (
    <ResultsLayout form={form} lastUpdated={lastUpdated}>
      <PaginatedSearchResults
        buildResult={buildResult}
        columns={<th>{l('Name')}</th>}
        pager={pager}
        query={query}
        results={results}
        uncappedTotalHits={uncappedTotalHits}
      />
      {isRelationshipEditor($c.user) ? (
        <p>
          {exp.l_admin('Alternatively, you may {uri|add a new genre}.', {
            uri: '/genre/create?edit-genre.name=' +
              encodeURIComponent(query),
          })}
        </p>
      ) : null}
    </ResultsLayout>
  );
}

export default GenreResults;
