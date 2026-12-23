/*
 * @flow
 * Copyright (C) 2018 MetaBrainz Foundation
 *
 * This file is part of MusicBrainz, the open internet music database,
 * and is licensed under the GPL version 2, or (at your option) any
 * later version: http://www.gnu.org/licenses/gpl-2.0.txt
 */

import type {CowContext} from 'mutate-cow';
import mutate from 'mutate-cow';
import * as React from 'react';

import Autocomplete2, {
  createInitialState as createInitialAutocompleteState,
} from '../../common/components/Autocomplete2.js';
import autocompleteReducer
  from '../../common/components/Autocomplete2/reducer.js';
import type {
  ActionT as AutocompleteActionT,
  StateT as AutocompleteStateT,
} from '../../common/components/Autocomplete2/types.js';
import SelectField from '../../common/components/SelectField.js';
import Warning from '../../common/components/Warning.js';
import {FLUENCY_NAMES} from '../../common/constants.js';
import {
  DB_STAGING_TESTING_FEATURES,
  LOCAL_ACCOUNTS_ENABLED,
  METABRAINZ_URL,
} from '../../common/DBDefs-client.mjs';
import {createAreaObject} from '../../common/entity2.js';
import {N_lp_attributes} from '../../common/i18n/attributes.js';
import FieldErrors from '../../edit/components/FieldErrors.js';
import FormCsrfToken from '../../edit/components/FormCsrfToken.js';
import FormLabel from '../../edit/components/FormLabel.js';
import FormRow from '../../edit/components/FormRow.js';
import FormRowEmailLong from '../../edit/components/FormRowEmailLong.js';
import FormRowPartialDate, {
  type ActionT as PartialDateActionT,
  runReducer as runPartialDateReducer,
} from '../../edit/components/FormRowPartialDate.js';
import FormRowSelect from '../../edit/components/FormRowSelect.js';
import FormRowTextArea from '../../edit/components/FormRowTextArea.js';
import FormRowURLLong from '../../edit/components/FormRowURLLong.js';
import FormSubmit from '../../edit/components/FormSubmit.js';
import {pushCompoundField} from '../../edit/utility/pushField.js';

type UserLanguageFieldT = CompoundFieldT<{
  readonly fluency: FieldT<FluencyT | null>,
  readonly language_id: FieldT<string | null>,
}>;

type EditProfileFormT = FormT<{
  readonly area: AreaFieldT,
  readonly biography: FieldT<string>,
  readonly birth_date: PartialDateFieldT,
  readonly csrf_token: FieldT<string>,
  readonly email: FieldT<string>,
  readonly gender_id: FieldT<string>,
  readonly languages: RepeatableFieldT<UserLanguageFieldT>,
  readonly username: FieldT<string>,
  readonly website: FieldT<string>,
}>;

/* eslint-disable ft-flow/sort-keys */
type ActionT =
  | {readonly type: 'add-language'}
  | {readonly type: 'remove-language', readonly index: number}
  | {
      readonly action: AutocompleteActionT<AreaT>,
      readonly type: 'update-area',
    }
  | {
      readonly action: PartialDateActionT,
      readonly type: 'update-birth-date',
    };
/* eslint-enable ft-flow/sort-keys */

type StateT = {
  readonly area: AutocompleteStateT<AreaT>,
  readonly form: EditProfileFormT,
};

const genderOptions = {
  grouped: false as const,
  options: [
    {label: N_lp_attributes('Male', 'gender'), value: '1'},
    {label: N_lp_attributes('Female', 'gender'), value: '2'},
    {label: N_lp_attributes('Non-binary', 'gender'), value: '5'},
    {label: N_lp_attributes('Other', 'gender'), value: '3'},
  ],
};

const fluencyOptions = {
  grouped: false as const,
  options: [
    {label: FLUENCY_NAMES.basic, value: 'basic'},
    {label: FLUENCY_NAMES.intermediate, value: 'intermediate'},
    {label: FLUENCY_NAMES.advanced, value: 'advanced'},
    {label: FLUENCY_NAMES.native, value: 'native'},
  ],
};

function createInitialState(
  initialForm: EditProfileFormT,
): StateT {
  const areaField = initialForm.field.area;
  const areaSubfields = areaField.field;
  const gid = areaSubfields.gid.value ?? '';
  const id = parseInt(areaSubfields.id.value ?? '0', 10);
  const name = areaSubfields.name.value;
  return {
    area: createInitialAutocompleteState({
      entityType: 'area',
      htmlName: areaField.html_name,
      id: 'id-' + areaField.html_name,
      inputValue: name,
      label: lp('Location', 'user area'),
      selectedItem: id ? {
        entity: createAreaObject({gid, id, name}),
        id,
        name,
        type: 'option',
      } : null,
      showLabel: true,
    }),
    form: initialForm,
  };
}
function validateBirthYear(
  birthDateCtx: CowContext<PartialDateFieldT>,
): void {
  const birthDate = birthDateCtx.read();
  const year = String(birthDate.field.year.value ?? '');

  const minimumYearError = l('Birth year must be 1900 or later');
  const maximumYearError =
    l('Birth year must be no later than the current year');

  const pendingErrors = (birthDate.pendingErrors ?? []).filter(
    error => error !== minimumYearError && error !== maximumYearError,
  );

  if (/^\d{4}$/.test(year)) {
    const numericYear = Number(year);
    const currentYear = new Date().getFullYear();

    if (numericYear < 1900 && !pendingErrors.includes(minimumYearError)) {
      pendingErrors.push(minimumYearError);
    }

    if (
      numericYear > currentYear &&
      !pendingErrors.includes(maximumYearError)
    ) {
      pendingErrors.push(maximumYearError);
    }
  }

  birthDateCtx
    .set('pendingErrors', pendingErrors)
    .set(
      'errors',
      birthDate.errors.filter(error => pendingErrors.includes(error)),
    );
}
function reducer(state: StateT, action: ActionT): StateT {
  const newStateCtx = mutate(state);
  match (action) {
    {type: 'add-language'} => {
      pushCompoundField<{
        fluency: FluencyT | null,
        language_id: string | null,
      }>(newStateCtx.get('form', 'field', 'languages'), {
        fluency: null,
        language_id: null,
      });
    }
    {type: 'remove-language', const index} => {
      newStateCtx
        .get('form', 'field', 'languages', 'field')
        .write()
        .splice(index, 1);
    }
    {type: 'update-area', const action} => {
      newStateCtx.set(
        'area',
        autocompleteReducer(state.area, action),
      );
    }
    {type: 'update-birth-date', const action} => {
      const birthDateCtx = newStateCtx.get(
        'form',
        'field',
        'birth_date',
      );

      runPartialDateReducer(birthDateCtx, action);
      validateBirthYear(birthDateCtx);
    }
  }

  return newStateCtx.final();
}

component EditProfileForm(
  form as initialForm: EditProfileFormT,
  language_options: MaybeGroupedOptionsT,
) {
  const [state, dispatch] = React.useReducer(
    reducer,
    initialForm,
    createInitialState,
  );

  const areaDispatch = React.useCallback((
    action: AutocompleteActionT<AreaT>,
  ) => {
    dispatch({action, type: 'update-area'});
  }, [dispatch]);

  const removeLanguage = React.useCallback((
    languageIndex: number,
  ) => {
    dispatch({index: languageIndex, type: 'remove-language'});
  }, [dispatch]);

  const handleLanguageAdd = React.useCallback(() => {
    dispatch({type: 'add-language'});
  }, [dispatch]);
  const birthDateDispatch = React.useCallback((
    action: PartialDateActionT,
  ) => {
    dispatch({action, type: 'update-birth-date'});
  }, [dispatch]);

  const form = state.form;
  const field = form.field;
  const areaField = field.area.field;
  return (
    <form id="edit-profile-form" method="post">
      <FormCsrfToken form={form} />

      <input
        hidden
        id={'id-' + field.username.html_name}
        name={field.username.html_name}
        readOnly
        value={field.username.value}
      />

      {LOCAL_ACCOUNTS_ENABLED ? (
        <>
          {DB_STAGING_TESTING_FEATURES ? (
            <Warning
              message={l(
                `This is a development server. Your email address is not
                 private or secure. Proceed with caution!`,
              )}
            />
          ) : null}
          <FormRowEmailLong
            field={field.email}
            label={addColonText(l('Email'))}
            uncontrolled
          />
        </>
      ) : (
        <FormRow>
          <label>
            {addColonText(l('Email'))}
          </label>
          <p>
            {field.email.value}
          </p>
          <p className="no-label">
            {exp.l(
              `Your email address can be changed from your
               {profile|MetaBrainz profile}.
               If you change your email address, you will be required to
               verify it.`,
              {profile: METABRAINZ_URL + '/profile/edit'},
            )}
          </p>
        </FormRow>
      )}

      <FormRowURLLong
        field={field.website}
        label={addColonText(l('Website'))}
        uncontrolled
      />

      <FormRowSelect
        allowEmpty
        field={field.gender_id}
        label={addColonText(l('Gender'))}
        options={genderOptions}
        uncontrolled
      />

      <FormRow>
        <Autocomplete2
          dispatch={areaDispatch}
          state={state.area}
        />
        <FieldErrors field={areaField.gid} />
        <FieldErrors field={areaField.id} />
        <FieldErrors field={areaField.name} />
      </FormRow>
      <FormRow hasNoLabel>
        {l(
          `You can pick the level you prefer here: your country,
           region or city. Be as specific as you want to!`,
        )}
      </FormRow>

      <FormRowPartialDate
        dispatch={birthDateDispatch}
        field={field.birth_date}
        label={l('Birth date:')}
      />
      <FormRow hasNoLabel>
        {l(
          `We will use your birth date to display your age
           in years on your profile page.`,
        )}
      </FormRow>

      <FormRowTextArea
        field={field.biography}
        label={addColonText(l('Bio'))}
        uncontrolled
      />

      <FormRow>
        <FormLabel label={l('Languages known:')} />
        <ul className="inline">
          {field.languages.field.map((languageField, index) => (
            <li className="language" key={index}>
              <SelectField
                allowEmpty
                field={languageField.field.language_id}
                options={language_options}
                uncontrolled
              />
              <SelectField
                allowEmpty
                field={languageField.field.fluency}
                options={fluencyOptions}
                uncontrolled
              />
              <span className="buttons inline">
                <button
                  className="remove negative"
                  onClick={() => (removeLanguage(index))}
                  type="button"
                >
                  {l('Remove')}
                </button>
              </span>
              <FieldErrors field={languageField.field.language_id} />
              <FieldErrors field={languageField.field.fluency} />
            </li>
          ))}
          <li key="add">
            <span className="buttons">
              <button
                className="another"
                onClick={handleLanguageAdd}
                type="button"
              >
                {lp('Add language', 'interactive')}
              </button>
            </span>
          </li>
        </ul>
      </FormRow>

      <FormRow hasNoLabel>
        <FormSubmit label={lp('Save', 'interactive')} />
      </FormRow>
    </form>
  );
}

export default hydrate<React.PropsOf<EditProfileForm>>(
  'div.edit-profile-form',
  EditProfileForm,
) as component(...React.PropsOf<EditProfileForm>);
