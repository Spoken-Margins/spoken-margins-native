# Compliance register: what Spoken Margins should meet

**Not legal advice.** An agent wrote this from public sources and the code on `main`, checked on 2026-12-12. Nothing here settles a legal question: anything that turns on legal judgment is a question for counsel and points to [attorney-questions.md](attorney-questions.md). Unknowns are written as unknown.

## What this page is for

This page lists every legal, platform and safety requirement Spoken Margins should meet, and the standards worth aiming for. It is a standing register, kept current, so a step like the CyberTipline registration never again lives only in a runbook. No proof is attached to each line.

Each entry says what the requirement is and where it comes from, with a link. Then it gives three things in the same order. "Applies" says whether it applies now or only at the public release. "Now" means today's testers, who include the external friends beta with share links on. "Public release" means the App Store release and public share links, which wait for the lawyer. "Status" is one of five words: done, owner step, agent work, not applicable, or unknown. A question for counsel is an owner step, because the owner takes it to the lawyer. "To check" says how anyone can see where it stands.

Every owner step is also listed on #173. Every piece of agent work links its own issue.

## United States law

**DMCA designated agent.** The § 512(c) safe harbor for what users store on our server needs a designated agent, registered with the U.S. Copyright Office and named on our site. Sources: [17 U.S.C. § 512(c)(2)](https://www.law.cornell.edu/uscode/text/17/512) and the [Copyright Office's DMCA Directory FAQ](https://www.copyright.gov/dmca-directory/faq.html). Applies: now, because share links are on for testers. Status: done. The owner registered Proximity to Progress LLC; #173's status comments date the registration 2026-10-31, and the agent page is live (`Site/copyright/index.html`). A registration lasts three years, so it renews by 2029-10-31. To check: search the DMCA Directory for the LLC, and open spokenmargins.com/copyright.

**Reporting apparent child sexual abuse material.** A provider must report to NCMEC's CyberTipline as soon as reasonably possible after it gets actual knowledge of apparent child sexual abuse material. Since the REPORT Act this also covers apparent child sex trafficking and enticement of a minor, which can arrive as voice or text. A reported item is kept for one year. Source: [18 U.S.C. § 2258A](https://www.law.cornell.edu/uscode/text/18/2258A). Applies: now. Status: owner step. The server side is built (#2235): a report holds the link for a year, unread. Still open are two owner steps from the [runbook](cybertipline-runbook.md): registering with NCMEC as an electronic service provider (step B), and encrypting the disk the held links sit on (step A, in the security chapter). What a tip must contain when we can't read the content is for counsel (D18 and question 3). To check: the open lines on #173.

**Children's privacy (COPPA).** COPPA covers a service directed at children under 13, or one with actual knowledge that it collects a child's personal information. The FTC's amended rule took effect in 2025, with a compliance date of 2026-04-22 ([rule text, 16 C.F.R. Part 312](https://www.ecfr.gov/current/title-16/chapter-I/subchapter-C/part-312); [dates](https://www.hunton.com/privacy-and-cybersecurity-law-blog/coppa-rule-amendment-compliance-deadline-approaches)). Applies: at the public release, if at all. Status: unknown, owner step for counsel. On today's facts the app isn't directed at children, has no age gate or accounts, and keeps nothing linked to a person (D8, D11), which points to not applicable; counsel confirms. The answer changes if the app ever aims at young students, such as a classroom flow, or adds accounts. To check: re-read this entry whenever accounts or a school audience are designed.

**State app store age laws.** Texas, Utah and Louisiana passed laws that make app stores check age and get parental consent, with duties for developers too: use the store's age signal, and tell parents about significant changes. A federal judge blocked the Texas law (SB 2420) on 2025-12-23, and Texas appealed ([Texas Public Radio](https://www.tpr.org/news/2025-12-23/federal-judge-blocks-texas-app-store-age-verification-law-from-taking-effect-in-the-new-year)). Apple's tool for developers is its Declared Age Range API. Applies: at the public release. Status: unknown, owner step for counsel. Whether these laws reach a free app with no accounts, where the appeal stands, and the Utah and Louisiana dates were not checked. To check: the appeal's status and Apple's developer news on age assurance.

**State privacy laws.** Laws such as California's CCPA apply above revenue or data-volume thresholds, and other states have their own. D8 records that we are far below the CCPA's thresholds and keep nothing linked to a person. Applies: at the public release. Status: unknown, owner step for counsel. Only the CCPA was weighed in D8; the other states were not checked one by one. To check: D8 in the attorney questions, once a year and whenever revenue or accounts change.

**New York's hateful-conduct law.** General Business Law § 394-ccc asks a social media network for a way to report hateful conduct and a published policy (named in [content-policy-draft.md](content-policy-draft.md)). Applies: at the public release. Status: agent work (#2239, the Report this link form and its handling); whether a private sharing app counts as a social media network is for counsel (question 5). To check: #2239 and the site's content policy page.

**Intimate images (the Take It Down Act).** The federal removal duty is about intimate visual depictions. Share links carry voice and text, never images, so the owner dropped the image-removal page (#3867, D21); the report form keeps an "Intimate content shared without consent" category. Applies: now. Status: owner step for counsel: whether that is enough is part of question 5. To check: question 5, and this entry again if image sharing ever ships.

**Defamation, harassment and repeat infringers.** The report form, the content policy and a strike plan for repeat infringers with no accounts cover these. Applies: now. Status: agent work (#2239 the form, #1728 the strikes) and owner step for counsel (questions 4 and 5). To check: those two issues.

## Apple's App Store rules

**User content, guideline 1.2.** An app with user content must have a way to filter objectionable material from being posted, a way to report it with timely responses, a way to block abusive users, and published contact details ([App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/#user-generated-content)). Applies: at the App Store release. Status, in four parts:

1. Reporting: agent work. Report this link is built for share links; it opens the link's page, where a form needs no account. Still open are the form's handling (#2239), Report and Hide in the app (#1729), and report, hide and takedown from the recipient's phone (#2846).
2. Blocking: agent work. Hide this sender and Hide this Margin work on the listener's own phone. Blocking a repeat abuser at the server is #1728.
3. Contact details: done. The site's support, privacy and content-policy pages name the contact address.
4. Filtering: unknown. Nothing is public, and Margins reach you only from someone who sent you a file or link. The review note in [app-store-submission.md](../launch/app-store-submission.md) explains hiding and reporting but doesn't mention a filter. It stays unknown until App Review answers.

To check: that review note and the four issues.

**Privacy label and privacy manifest.** The App Store privacy label must match what the app collects, and each target carries a privacy manifest ([Apple](https://developer.apple.com/app-store/app-privacy-details/)). Applies: at the App Store release. Status: agent work. The label is drafted in app-store-submission.md, section 1, and D9 declares the App Attest key. Four `PrivacyInfo.xcprivacy` files exist, for the app, the widget, the share extension and the browser text extension. The public privacy page doesn't mention Margins to Zotero yet (#6186), and the privacy wording must match the server's code (#2842). To check: compare section 1 with the manifests and the site's privacy page.

**Account deletion, guideline 5.1.1(v).** An app that lets people create an account must let them delete it in the app (same guidelines page). Applies: only once accounts exist. Status: not applicable, because there are no accounts. To check: this entry again the day accounts or subscriptions are designed (#173 already plans for them).

**Age rating.** Answer Apple's age rating questions honestly, so parental controls work (guideline 2.3.6). Applies: at the App Store release. Status: owner step. D11 takes at least 13+, and the questionnaire draft in app-store-submission.md leaves profanity and mature themes to the owner, because some starter podcasts are explicit. To check: that draft.

**Export compliance.** Every upload declares whether the app uses encryption that isn't exempt. The app says it doesn't (`ITSAppUsesNonExemptEncryption: false` in `project.yml`). Checked 2026-12-14 (#6196): the app encrypts only through Apple's own frameworks (HTTPS, and CryptoKit to seal shared content), its other cryptography is signatures and hashes, and a finished mass-market app owes no year-end self-classification report, so `false` stays. Applies: now, on every upload, and again when Privacy Pass tokens (the one algorithm the app implements itself) are wired in. Status: done by agent reading; counsel confirms in one line (attorney question 7). To check: app-store-submission.md, section 3, "Export compliance".

**Apple's developer agreement.** The agreement has the developer promise it holds the rights to what goes to Apple's software, and its indemnity covers user content. The team moved to the LLC; #173's status comment dates that 2026-12-04. Applies: now. Status: owner step for counsel (questions 1 and 6). To check: those questions.

## Other regions

The working plan is the United States first. Next come Canada, Australia, New Zealand and Singapore. The UK and the EU follow once their paperwork is done. Japan, Korea, South Africa and India wait (D8, and the region research of 2026-12-01 in #5634's comments). Nothing in this chapter applies until the app is offered in that region.

**EU trader status (Digital Services Act).** Since 2025-02-17, Apple has removed apps from the EU storefront when their developer hasn't declared trader status ([Apple](https://developer.apple.com/news/?id=einwn76m)). Apple treats any revenue from the app as making you a trader, and a trader's phone number and email show on the product page. Applies: at the EU release. Status: owner step, in App Store Connect. To check: App Store Connect, Business, trader status.

**EU and UK data protection (GDPR, UK GDPR).** A company outside the EU or UK that processes residents' personal data may need a named representative there. Applies: at the EU or UK release. Status: unknown, owner step for counsel. D8 says we store nothing linked to a person; whether a representative is still needed was not checked. To check: D8 and counsel's answer.

**UK Online Safety Act.** A user-to-user service with UK users, however small, must carry out an illegal-content risk assessment and a children's access assessment. Only effective age checks let a service conclude children can't reach it ([Ofcom industry bulletin](https://www.ofcom.org.uk/online-safety/illegal-and-harmful-content/online-safety-industry-bulletins/online-safety-industry-bulletin-2)). Applies: at the UK release. Status: owner step: the two assessments, and counsel on whether private file and link sharing counts as user-to-user. The content policy draft was written with section 20 in mind. To check: both assessments listed on #173.

**EU Digital Services Act duties for hosting.** Articles 16 and 17 require notice and action, and a statement of reasons when content is removed. Applies: at the EU release. Status: agent work, through the report form (#2239) and the content policy. To check: #2239.

**Australia, Canada, New Zealand, Singapore.** Applies: at each release. Status: unknown. Australia's under-16 social media rule may not reach this app, but that self-assessment isn't written, and nothing else was checked. To check: this entry before the second wave.

**South Africa.** The region research of 2026-12-01 (#5634's comments) found that the Constitutional Court upheld the Copyright Amendment Bill's fair use clause on 2026-06-26 and sent its education clauses back to Parliament, so it is not law yet. Applies: deferred with that wave. Status: unknown. To check: this entry before that wave.

**China.** Applies: only if the app is offered there. Status: not applicable today; the app isn't offered there, and an ICP filing would be needed. To check: the App Store Connect storefront list.

## Security standards to aim for

**Encryption in transit.** The aim is HTTPS everywhere, with browsers told to stay on HTTPS. Applies: now. Status: agent work (#6194). Plain http already redirects to https, and the server answers over TLS 1.3 (checked 2026-12-01), but no `Strict-Transport-Security` header is sent (checked 2026-12-12 on spokenmargins.com). To check: `curl -sI https://spokenmargins.com/` and look for the header.

**Encryption at rest on the server.** Held reported links carry their keys, so the disk under `/var/lib/smserver` must be encrypted (runbook step A). Applies: now, and it must be met before the public release. Status: owner step, because the fix touches the server and his hosting account. A check from inside the server on 2026-12-01 found plain ext4 with no encryption layer; whether the provider encrypts its own disks underneath is unknown. To check: `lsblk -f` on the server, or the provider's answer recorded on #173.

**End-to-end encryption of shared content.** The share page, its preview text and the packet are encrypted on the sender's phone; the key travels only in the link, so the server can't read what it holds (D20). Applies: now. Status: done. To check: D20 and the share-link code.

**Keys, secrets and data on the phone.** The standing rule keeps server and App Store keys out of the repository, in GitHub secrets or on the server, and deploys wait for the owner's Approve tap. The app was assessed once against the [OWASP Mobile Application Security Verification Standard](https://mas.owasp.org/MASVS/) 2.1.0 on 2026-12-14 ([masvs-assessment.md](../security/masvs-assessment.md), #6197). Recordings and the Library keep the iOS default protection (encrypted until the first unlock after a restart), on purpose, because stronger protection would stop Lock Screen listening and locked-phone saves; service tokens are in the Keychain, this device only. Applies: before the public release. Status: assessed; three gaps are agent work: a Content-Security-Policy for the web listener and share-link pages (#6272), a scheduled check of dependencies for known vulnerabilities (#6273), and a way for a sender to withdraw a share link (#6274). Two more were already tracked: share-link uploads aren't yet tied to a genuine app (App Attest on hold, #4897, #4134), and the server disk above. To check: the assessment page and those issues.

## Accessibility

**What we already do.** Design passes check the largest text size (AX5), and a colour contrast guard runs in the tests. Applies: now. Status: done for each design pass, as a standing practice. To check: `ops/claude/design-pass-brief.md` and `ExperienceColorContrastGuardTests`.

**Apple's Accessibility Nutrition Labels.** The labels are voluntary today; Apple says they will be required for new apps and updates later ([App Store Connect Help](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/overview-of-accessibility-nutrition-labels)). Applies: at the App Store release. Status: draft answers written (#6195): Audio Descriptions is not claimed (no video), and the other eight stay unknown until a Test Desk pass over the common tasks (#6267); entering them is the owner's step, listed on #173. To check: `docs/launch/app-store-submission.md`, section 8.

**The web pages: WCAG 2.2, level AA.** The share page, the web listener and the site should meet [WCAG 2.2](https://www.w3.org/TR/WCAG22/) level AA, the usual target. On 2026-12-14 an axe-core scan of every site page, the web listener, a share link's screens and the link server's page (phone and laptop sizes, light and dark) found three text-contrast failures, all fixed, and a keyboard-only walk of a share link reached every control. The statement page `Site/accessibility/` names the target, the gaps and the contact, and claims no conformance. Applies: before the public release. Status: agent work; a screen-reader pass by a person is still owed (#6198), and the statement goes live with the next site deploy. To check: `cd Web && npx playwright test -c e2e/a11y/playwright.config.ts`, then `artifacts/a11y/summary-*.md`.

**European Accessibility Act.** It has applied since 2025-06-28 to certain products and services, such as e-commerce, and exempts microenterprises (fewer than 10 staff and no more than €2 million a year) for services ([Directive 2019/882](https://eur-lex.europa.eu/eli/dir/2019/882/oj)). Applies: at the EU release, if at all. Status: unknown, owner step for counsel: whether this app is a covered service, and whether the LLC's microenterprise exemption holds. To check: counsel's answer.

## Keeping this page current

1. Whoever adds a feature that stores, shares or shows user content, or adds accounts, payments or a new region, re-reads the matching chapter in the same PR.
2. Each new owner step goes on #173. Each piece of agent work gets an issue linked here.
3. Dates that expire are listed here: the DMCA agent renews by 2029-10-31.
4. Every "unknown" line is re-checked before the public release.

## Sources

Issues: #173 (legal setup and owner steps), #1728, #1729, #2235, #2239, #2842, #2846, #3867, #4897, #5634 (this register), #6186, #6194, #6195, #6196, #6197, #6198, #6267, #6272, #6273, #6274.

Repository pages: [attorney-questions.md](attorney-questions.md) (questions 1 to 6 and decisions D1 to D21), [cybertipline-runbook.md](cybertipline-runbook.md), [content-policy-draft.md](content-policy-draft.md), [privacy-policy-draft.md](privacy-policy-draft.md), [app-store-submission.md](../launch/app-store-submission.md), [masvs-assessment.md](../security/masvs-assessment.md), `Site/copyright/index.html`, `ops/claude/design-pass-brief.md`.
