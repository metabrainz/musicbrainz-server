/*
 * Copyright (C) 2026 MetaBrainz Foundation
 *
 * This file is part of MusicBrainz, the open internet music database,
 * and is licensed under the GPL version 2, or (at your option) any
 * later version: http://www.gnu.org/licenses/gpl-2.0.txt
 */

import * as React from 'react';
import * as ReactDOMClient from 'react-dom/client';
import test from 'tape';

import sleep from '../../../common/utility/sleep.js';
import withLoadedTypeInfo from '../../../edit/components/withLoadedTypeInfo.js';

function Wrapped() {
  return <p className="wrapped">{'loaded'}</p>;
}

const Loaded = withLoadedTypeInfo(Wrapped, new Set(['language']));

function htmlResponse() {
  return new Response('<!DOCTYPE html><html></html>', {
    headers: {'Content-Type': 'text/html'},
    status: 200,
  });
}

function jsonResponse() {
  return new Response(JSON.stringify({language_list: []}), {
    headers: {'Content-Type': 'application/json'},
    status: 200,
  });
}

async function mount() {
  const container = document.createElement('div');
  document.body.appendChild(container);
  const root = ReactDOMClient.createRoot(container);
  root.render(<Loaded />);
  await sleep(300);
  return {
    container,
    unmount() {
      root.unmount();
      container.remove();
    },
  };
}

test('withLoadedTypeInfo stops after a failed load and can retry', async function (t) {
  t.plan(6);

  const originalFetch = globalThis.fetch;
  let requests = 0;
  let failing = true;
  globalThis.fetch = function () {
    requests += 1;
    return Promise.resolve(failing ? htmlResponse() : jsonResponse());
  };

  const view = await mount();
  try {
    const errors = view.container.querySelectorAll('ul.errors > li');
    t.equal(errors.length, 2, 'shows the load error once, plus the retry button');
    t.ok(requests <= 2, 'does not keep refetching after the failure, got ' + requests + ' requests');

    const requestsAfterFailure = requests;
    await sleep(800);
    t.equal(requests, requestsAfterFailure, 'request count stays the same while the error is shown');
    t.equal(
      view.container.querySelectorAll('ul.errors > li').length,
      2,
      'the error is not repeated',
    );

    failing = false;
    const button = view.container.querySelector('ul.errors button');
    t.ok(button, 'offers a retry button');
    button.click();
    await sleep(500);
    t.equal(
      view.container.querySelector('.wrapped')?.textContent,
      'loaded',
      'renders the wrapped component after a successful retry',
    );
  } finally {
    view.unmount();
    // eslint-disable-next-line require-atomic-updates -- restore the stub
    globalThis.fetch = originalFetch;
  }
});
