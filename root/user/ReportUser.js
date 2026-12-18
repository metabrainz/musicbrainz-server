/*
 * @flow strict
 * Copyright (C) 2018 MetaBrainz Foundation
 *
 * This file is part of MusicBrainz, the open internet music database,
 * and is licensed under the GPL version 2, or (at your option) any
 * later version: http://www.gnu.org/licenses/gpl-2.0.txt
 */

import * as React from 'react';

import UserAccountLayout from '../components/UserAccountLayout.js';
import {CONTACT_URL} from '../constants.js';
import {SanitizedCatalystContext} from '../context.mjs';
import {
  getRestrictionsMessage,
  getRestrictionsVisibleToUser,
} from '../static/scripts/common/utility/privileges.js';
import FormCsrfToken
  from '../static/scripts/edit/components/FormCsrfToken.js';
import FormRow from '../static/scripts/edit/components/FormRow.js';
import FormRowCheckbox
  from '../static/scripts/edit/components/FormRowCheckbox.js';
import FormRowSelect
  from '../static/scripts/edit/components/FormRowSelect.js';
import FormRowTextArea
  from '../static/scripts/edit/components/FormRowTextArea.js';
import FormSubmit from '../static/scripts/edit/components/FormSubmit.js';

type ReportReasonT =
  | 'enforcing_guidelines'
  | 'ignoring_guidelines'
  | 'other'
  | 'spam'
  | 'unresponsiveness'
  | 'voting';

type ReportUserFormT = FormT<{
  readonly csrf_token: FieldT<string>,
  readonly message: FieldT<string>,
  readonly reason: FieldT<ReportReasonT>,
  readonly reveal_address: FieldT<boolean>,
  readonly send_to_self: FieldT<boolean>,
}>;

const reportReasonOptions = {
  grouped: false as const,
  options: [
    {
      label: N_l('Editor is spamming'),
      value: 'spam',
    },
    {
      label: N_l('Editor is unresponsive to edit notes'),
      value: 'unresponsiveness',
    },
    {
      label: N_l('Editor intentionally ignores accepted guidelines'),
      value: 'ignoring_guidelines',
    },
    {
      label: N_l('Editor is overzealous in enforcing guidelines as rules'),
      value: 'enforcing_guidelines',
    },
    {
      label: N_l('Editor engages in overzealous or abusive yes/no voting'),
      value: 'voting',
    },
    {
      label: N_l(
        'Editor has violated some other part of our Code of Conduct',
      ),
      value: 'other',
    },
  ],
};

component ReportUser(form: ReportUserFormT, user: AccountLayoutUserT) {
  const $c = React.useContext(SanitizedCatalystContext);
  const restrictionsMessage = getRestrictionsMessage(
    getRestrictionsVisibleToUser(user, $c.user),
  );

  return (
    <UserAccountLayout
      entity={user}
      page="report"
      title={lp('Report user', 'header')}
    >
      <h2>{lp('Report user', 'header')}</h2>

      {user.deleted ? (
        <p>
          {exp.l(
            `This user account has already been deleted,
             so there’s probably no need to report it.
             If you feel there’s a problem that still needs action,
             please {link|contact us}.`,
            {link: CONTACT_URL},
          )}
        </p>
      ) : (
        <>
          {restrictionsMessage == null ? null : (
            <p>{restrictionsMessage}</p>
          )}

          <p>
            {exp.l(
              `Please review our {uri|Code of Conduct} before
               sending a report.`,
              {uri: {href: '/doc/Code_of_Conduct', target: '_blank'}},
            )}
          </p>

          <p>
            {exp.l(
              `Your report will be sent to our {uri|account administrators},
               who will decide what action to take.`,
              {uri: {href: '/privileged', target: '_blank'}},
            )}
          </p>

          <p>
            <strong>{addColonText(l('Note'))}</strong>
            {' '}
            {exp.l(
              `Be sure to provide direct links to examples of the behaviour
               you’re reporting (for example, use
               “<code>https://musicbrainz.org/edit/23</code>”
               instead of “edit #23”, and use
               “<code>https://musicbrainz.org/edit/42</code> and
               <code>https://musicbrainz.org/edit/43</code>”
               instead of
               “<code>https://musicbrainz.org/user/SomeUser/edits</code>”).
               Providing links makes it much easier for the recipients of the
               report to look into the issues; a report without links is
               unlikely to be acted on fast, since it will require a lot of
               additional research.`,
            )}
          </p>

          <form className="report-form" method="post">
            <FormCsrfToken form={form} />

            <FormRowSelect
              field={form.field.reason}
              label={addColonText(l('Reason'))}
              options={reportReasonOptions}
              uncontrolled
            />

            <FormRowTextArea
              cols={50}
              field={form.field.message}
              label={addColonText(l('Message'))}
              required
              rows={10}
              uncontrolled
            />

            <FormRowCheckbox
              field={form.field.reveal_address}
              help={
                <p>
                  {exp.l(
                    `If you don’t want our admins to contact you further
                     regarding this report, you can uncheck the checkbox
                     above.
                     <br />
                     We recommend leaving it checked, so that you can be
                     contacted if the report is resolved or the admins
                     need more information.`,
                  )}
                </p>
              }
              label={l('Receive email updates about this report')}
              uncontrolled
            />

            <FormRowCheckbox
              field={form.field.send_to_self}
              label={l('Send a copy to my own email address')}
              uncontrolled
            />

            <FormRow hasNoLabel>
              <FormSubmit label={l('Send')} />
            </FormRow>
          </form>
        </>
      )}
    </UserAccountLayout>
  );
}

export default ReportUser;
