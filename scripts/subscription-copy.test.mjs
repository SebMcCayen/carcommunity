import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

for (const [locale, freeRsvp, freeCheckIn, names, action] of [
  ['en', /RSVP[^.]*free/i, /check-in[^.]*free/i, /attendee names/i, 'See Plus and Supporter'],
  ['sv', /anmälan[^.]*gratis/i, /incheckning[^.]*gratis/i, /deltagarnamn/i, 'Se Plus och Supporter'],
]) {
  test(`${locale} event copy matches free check-in and paid attendee names`, () => {
    const { events, subscription } = JSON.parse(
      readFileSync(new URL(`../contracts/localization/${locale}.json`, import.meta.url), 'utf8'),
    );
    for (const key of ['memberRequiredBody', 'memberGateBody', 'upgradeDetailsBody']) {
      assert.match(events[key], freeRsvp, key);
    }
    for (const body of [events.memberGateBody, events.upgradeDetailsBody, subscription.memberRequiredBody]) {
      const [freeBenefits, paidBenefits] = body.split('.');
      assert.match(freeBenefits, freeCheckIn);
      assert.match(paidBenefits, names);
      assert.match(paidBenefits, /Plus.+Supporter/);
    }
    assert.match(subscription.plusBody, names);
    assert.doesNotMatch(subscription.plusBody, /check-in|incheckning/i);
    assert.equal(events.upgradeDetailsAction, action);
    assert.doesNotMatch(events.memberRequiredTitle, /Membership|Medlem/);
  });
}
