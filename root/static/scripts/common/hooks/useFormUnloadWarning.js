/*
 * @flow strict
 * Copyright (C) 2025 MetaBrainz Foundation
 *
 * This file is part of MusicBrainz, the open internet music database,
 * and is licensed under the GPL version 2, or (at your option) any
 * later version: http://www.gnu.org/licenses/gpl-2.0.txt
 */

import {useEffect, useRef} from 'react';

export default function useFormUnloadWarning(hasChanges: boolean = false) {
  const inputsChanged = useRef(false);

  // The caller can also report edits that did not fire a DOM event.
  useEffect(() => {
    inputsChanged.current ||= hasChanges;
  }, [hasChanges]);

  useEffect(() => {
    let lastSubmit: Event | null = null;

    const form = document.querySelector('#page form');

    if (!form) {
      return;
    }

    function setInputsChanged() {
      inputsChanged.current = true;
      lastSubmit = null;
    }

    function rememberSubmit(event: Event) {
      lastSubmit = event;
    }

    function addFormUnloadWarning(event: Event) {
      // React may cancel submission after the native form listener runs.
      if (lastSubmit && !lastSubmit.defaultPrevented) {
        return;
      }

      // Check if there are pending relationship or URL changes.
      if (!inputsChanged.current && !form?.querySelector([
        '#relationship-editor .rel-add',
        '#relationship-editor .rel-edit',
        '#relationship-editor .rel-remove',
        '#external-links-editor .rel-add',
        '#external-links-editor .rel-edit',
        '#external-links-editor .rel-remove',
      ].join(', '))) {
        return;
      }

      if (MUSICBRAINZ_RUNNING_TESTS) {
        sessionStorage.setItem('didShowBeforeUnloadAlert', 'true');
      }

      event.preventDefault();
    }

    /*
     * This is somewhat heavy-handed, in that it will still warn even if the
     * user changes an input back to its original value.
     */
    form.addEventListener('input', setInputsChanged);
    form.addEventListener('change', setInputsChanged);
    form.addEventListener('submit', rememberSubmit);

    window.addEventListener('beforeunload', addFormUnloadWarning);
    // eslint-disable-next-line consistent-return
    return () => {
      form.removeEventListener('input', setInputsChanged);
      form.removeEventListener('change', setInputsChanged);
      form.removeEventListener('submit', rememberSubmit);
      window.removeEventListener('beforeunload', addFormUnloadWarning);
    };
  }, []);
}
