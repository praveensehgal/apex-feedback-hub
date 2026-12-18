# APEX Feedback Hub: FAQ for IT

For the DBAs, APEX developers and administrators who install, run and support the Feedback Hub.
It assumes you know Oracle APEX and have not seen this product before. It describes product
version **0.1.1**, application **Release 1.0.62**. The step-by-step procedures are in
`INSTALL.md`, every setting is in `CONFIGURATION.md`, and upgrades are in `UPGRADE-AND-ROLLBACK.md`.
This FAQ explains how the parts fit together and answers the questions those documents don't.

Page numbers below are pages of the Hub application. *Admin* means a user who holds the
`AFH_ADMIN` role. The same text is in the Hub itself, under **Administration > FAQ for IT**
(page 68), for application owners and admins.

---

## 1. The product in brief

### What is the Feedback Hub?

An Oracle APEX application for collecting feedback and managing tickets. Users press **Feedback**
on any page of an integrated APEX application (the *host application*). The Hub opens in an
overlay on top of that page, captures what the user was looking at, and files a ticket.
Developers then triage, discuss, fix, test and close the ticket in the Hub. Every step is recorded.

### What does it capture that a generic bug tracker can't?

It runs inside APEX, so the ticket records:

- the application, page, environment and adapter version, taken from a trusted launch rather
  than a URL anyone could edit;
- every page item's name, type and value, both what the browser shows and what the server holds
  in session state, so a developer can see the user's unsaved changes;
- a screenshot of the page, which the user can annotate (arrows, boxes, freehand, blur, text);
- browser, viewport, locale, time zone and APEX version.

Passwords, tokens, cookies and anything that looks like a credential are never captured. See
section 3.

### Who uses which part?

| Who | Uses |
|---|---|
| Anyone signed in to a host application | Feedback button, My Work, All Feedback, ticket pages, notifications |
| Testers | The above, plus test requests and recording test results |
| Developers | The above, plus Developer Workbench (queue, board, bulk actions, workload) and Releases |
| Application owners | The above, plus routing rules and releases for their applications |
| Admins | Everything, including Administration (pages 60 to 67) |

### What gets installed?

| Part | Where | What it is |
|---|---|---|
| Database layer | One schema (`AFH` by default) | 37 tables, 46 views, 24 PL/SQL packages, 6 scheduler jobs |
| Hub application | The APEX workspace that owns your host applications | One application, 33 pages, imported with `AFH` as its parsing schema |
| Host adapter | Each host application | Two JavaScript files and one CSS file as static files, one Global Page region, one navigation entry |

Business rules live in the packages. The pages only call package APIs and read `AFH_V_*` views.

### Does it need anything outside the database and APEX?

No. There is no separate web server, message queue, search engine, CDN or external AI
service. Mail goes through `APEX_MAIL`. Duplicate matching uses `UTL_MATCH`. The one
third-party browser library (html2canvas, for screenshots) ships as a static file with its
license.

### How many Hubs do we need?

One per APEX instance. A Hub serves every host application in the instance it is installed
in. If DEV, TEST and PROD are separate instances (the usual case), each gets its own Hub,
installed the same way. Use the same Hub application ID in all three so host settings match
across tiers. If one instance hosts several tiers, one Hub can serve them all: register each
environment against the application (section 5).

### What versions does it support?

Oracle Database 19c or later, and Oracle APEX 24.2 or later. All DDL and PL/SQL is written to
the 19c subset, and HTTPS in front of ORDS is required.

### What does it cost, and who owns the data?

The product is MIT-licensed. Releases are published at
https://github.com/praveensehgal/apex-feedback-hub. It is installed into your own database,
so tickets, attachments, users and mail delivery stay with you. There is no hosted service
and no telemetry. `LICENSE_KEY` exists only as a hook for a future release, and nothing checks
it today.

---

## 2. Installation, upgrades and versions

### What privileges does the install need?

A DBA creates the schema with `CREATE SESSION`, `TABLE`, `VIEW`, `SEQUENCE`, `PROCEDURE`,
`TRIGGER`, `JOB`, `TYPE` and `SYNONYM`, plus `EXECUTE ON sys.dbms_crypto`. It needs no DBA role
and no `APEX_ADMINISTRATOR_ROLE`. A workspace administrator then assigns the schema to the
workspace. Everything else runs as the product schema.

### How long does it take?

About 30 minutes per environment, plus wiring each host application (section 5).

### In what order do things happen?

1. Verify the bundle: `shasum -a 256 -c MANIFEST.sha256` must report every file `OK`.
2. Run `database/install/install.sql` as the product schema.
3. Import `apex/application/install.sql` into the workspace.
4. Attach your authentication scheme to the Hub (section 3).
5. Set the day-one configuration and create the first admin (section 4).
6. Enable the scheduler jobs you want (section 9).
7. Register each host application and install the adapter in it (section 5).

### Is the database install safe to re-run?

Yes. Every step checks before it creates or changes anything, and the seed never overwrites a
value you have changed. Re-running the same version is the normal way to repair a partial
install. The installer refuses a schema that holds a *different* product version
(`AFH-INS-005`); a different version goes through `database/upgrades`.

### How do I know the install worked?

The script ends with `install complete` and no `ORA-` lines, and this returns `0`:

```sql
SELECT COUNT(*) FROM user_objects
 WHERE status = 'INVALID' AND object_name NOT LIKE 'AFH\_TEST\_%' ESCAPE '\';
```

### Why are some `AFH_TEST_*` packages invalid?

That is intended. They are the product's own test harness. Their test-only code is compiled out
of a customer installation, so they stay invalid and nothing calls them. Leave them out of your
invalid-object checks, as the query above does.

### Why does every application import reset the sign-in?

The authentication scheme is part of the APEX application, so importing a new release with
*Replace* puts the bundle's placeholder scheme (Oracle APEX Accounts) back as current. Re-attach
your scheme and make it current after every import, before users return. Export your scheme
once (Shared Components, Authentication Schemes) so this takes two minutes. Everything else you
configure lives in the database and survives the import: applications, environments, routing
rules, users, roles, templates and tickets.

### What is the order for an upgrade?

Database first, then the application. A new application release may call package code the old
database layer doesn't have, but never the reverse. Schedule the application import when users
are off, because a full import ends every session of that application.

### There are two version numbers. What do they mean?

| Number | Example | Where to read it | Changes when |
|---|---|---|---|
| Product version | `0.1.1` | `AFH_INSTALL_CONFIG.PRODUCT_VERSION`, page 60 | the database layer changes |
| Application release | `Release 1.0.62` | `APEX_APPLICATIONS.VERSION`, or App Builder | anything in the APEX application changes |

A public release is tagged with both, for example `v0.1.1-r1.0.62`.

### How do I roll back?

- **Application import failed:** APEX rolls it back and the previous application is untouched.
- **New application misbehaves:** re-import the previous bundle over the same ID and re-attach
  your authentication scheme.
- **Remove the Hub completely:** delete the application first, then run
  `database/uninstall/uninstall.sql` with `DEFINE afh_confirm_uninstall = 'YES'`. Take
  `expdp ... schemas=AFH` first if you want to keep the tickets. `DEFINE afh_keep_data = 'YES'`
  drops the code and keeps the tables.

Nothing in the install or uninstall touches a host application's schema, except the optional
signed-envelope package (section 5).

### Do we need the Docker stack or the test scripts?

No. The bundle leaves out the development stack, the test harness runner and the demo data. The
Hub installs into your existing database and APEX instance.

---

## 3. Identity, sign-in and security

### Does the Hub have its own login?

No. The Hub trusts the identity the host application has already established. It never sees a
password. There are two ways to pass that identity:

| Mode | Use when | How it works |
|---|---|---|
| **Shared session** (default) | The Hub and the host are in the same APEX workspace | The Hub's authentication scheme uses the host's session cookie name, so the user's existing APEX session is valid in the Hub |
| **Signed envelope** | Different workspaces or instances | A PL/SQL package in the host schema signs a short-lived launch token (HMAC-SHA256) with a secret shared with the Hub |

### What exactly do I set up for shared session?

In the Hub application, copy the host's authentication scheme (or create the same type with the
same settings) and make it current. The setting that matters is **Session cookie name**, which
must be identical to the host's. Keep the secure-cookie flag on, and keep *Oracle APEX Accounts*
as a lockout fallback. Test it: sign in to the host, then open `f?p=<HUB_APP_ID>:1:&SESSION.` in
the same browser. You should be signed in with no second prompt.

### Who is the user, as far as the Hub is concerned?

The APEX `APP_USER` value, upper-cased and trimmed. The first time someone opens the Hub, a row
is created for them in `AFH_USERS`. When they sign in on the Hub's own login page, it also records
a display name and an e-mail address if it can find one. Users who arrive from a host application
get neither, so an admin or a job of yours fills them in (section 7).

### Why did the Feedback panel say "temporarily unavailable" after someone signed in again?

In shared-session mode the host and the Hub use the same session cookie. If someone signs in to
the Hub separately (a different account, or `f?p=<HUB_APP_ID>` on its own in the same browser),
that overwrites the shared cookie and the host's session no longer matches. Sign in once on the
host and open the Hub from there.

### Can a user forge a launch to file a ticket as someone else, or for another application?

No. Each press of Feedback creates a launch *handoff* that:

- expires after 120 seconds (`HANDOFF_TTL_SECONDS`, capped at 120);
- can be used once (a replayed nonce is refused);
- in shared mode, must come from the same APEX session as the signed-in user;
- in signed mode, must carry a valid signature from the host's PL/SQL;
- must name a registered, active application and environment.

A refused launch shows one generic message (`AFH-CTX-001`) that doesn't reveal which check
failed. The reason is written to `AFH_INTEGRATION_EVENTS.SAFE_DETAIL` (for example `EXPIRED`,
`REPLAY`, `SESSION`, `URL_POLICY`) and shown on Integration Health (page 67).

### Who can see what?

Every signed-in user can find and read every ticket: its description, public comments and public
attachments. This is deliberate, to stop people reporting the same problem twice. Roles control
actions, not visibility.

The sensitive parts are restricted to developers, application owners and admins, and checked on
the server on every read:

- the raw diagnostic snapshot (page items, server values, client facts);
- internal notes;
- restricted attachments.

Opening a ticket's diagnostic context is itself written to the audit log.

### What is never captured?

Password fields, and any item whose name looks like a credential (`passw`, `pwd`, `token`,
`secret`, `cookie`, `authorization`, `apikey`, `credential`), are recorded as *EXCLUDED* with no
value. The adapter filters them in the browser and the database filters them again on the
server. Session cookies and authentication tokens are never collected, logged or audited.

### Are uploads safe?

- Only the extensions in `ATTACH_ALLOWED_EXT` are accepted (default: PNG, JPG, JPEG, PDF, TXT,
  CSV, XLSX, DOCX).
- HTML, SVG, scripts and executables are always refused, whatever that list says.
- Image and PDF types must have a MIME type that matches the extension.
- Each file gets a SHA-256 checksum.
- Downloads are sent as attachments. Only images and PDFs display inline, and uploaded HTML is
  never rendered.
- Size limits are 25 MB per file and 100 MB per ticket by default.

### Can a comment carry a script?

No. Comments are stored as plain text with a small markup (bold, italic, code, lists, links,
@mentions). The HTML is built from that text only after everything has been escaped, and there is
no way to submit HTML. Links allow only http, https and mailto.

### Is there an audit trail?

Yes. `AFH_AUDIT_EVENTS` is append-only: an update or delete raises `AFH-SYS-002`. It records
ticket creation, field changes, assignments, comments and comment edits, merges, tests, status
changes, archiving, deletions, configuration changes, template changes and role grants. Each
change writes its audit row in the same transaction as the change.

### What is "Act As"?

It lets a signed-in person use the Hub as another user, to see what a submitter, tester, developer
or owner sees. **Act as** in the navigation bar lists the active users with their roles. While
acting, it reads *Acting as <name>* and offers **Revert**.

Two settings control it:

| Setting | Values | Who changes it |
|---|---|---|
| `ACT_AS_MODE` | `OFF` (default), `ADMIN` (administrators only), `ALL` (every signed-in user) | An administrator, on Configuration (page 60) |
| `ACT_AS_PERMITTED` | `N` (default): the mode stays `OFF`. `Y`: administrators may switch it on | A DBA, by SQL. Keep `N` in production |

To unlock a test environment, as the Hub schema:

```sql
UPDATE afh_install_config SET config_value = 'Y' WHERE config_key = 'ACT_AS_PERMITTED';
COMMIT;
```

Under `ALL`, any user can act as an administrator, so use it only where that is acceptable. Setting
the mode to `OFF` removes the list and ends every running switch at once: those people are themselves
again on their next click. So does closing the lock, deactivating the person, or, under `ADMIN`,
removing their administrator role. **Revert** then clears what is left of the switch.

### Does Act As change my user in the host application?

No. Only the Hub treats you as the other user, even when both share one APEX session.

### What is recorded when someone acts as another user?

Every switch and revert is an audit event (`ACT_AS_START`, `ACT_AS_END`) under the real person, and a
refused attempt is logged as a denial. What is done while acting (tickets, comments, status changes)
names the acted-as user as reporter, author or actor. The created-by and updated-by columns keep the
real person.

### What can't be done while acting?

Changing any setting, editing, activating or deactivating users, granting or revoking roles, and
changing application registrations or secrets. Revert first. These would otherwise outlive Act As. A
signed-envelope launch is also refused while acting, because its signed user is the real person.

---

## 4. Roles and user administration

### What roles are there?

Roles are cumulative. Each one includes everything below it:

`USER` < `TESTER` < `DEVELOPER` < `APP_OWNER` < `AFH_ADMIN`

| Role | Adds |
|---|---|
| `USER` (everyone) | Submit feedback, search and read tickets, comment, attach files, follow, "This affects me too", answer questions, reopen their own resolved report |
| `TESTER` | Record test results, pass or fail a fix |
| `DEVELOPER` | Triage, change official severity and priority, assign, move status, internal notes, root cause and resolution, merge duplicates, Developer Workbench, Releases |
| `APP_OWNER` | Routing rules, releases, and queue ownership for their applications |
| `AFH_ADMIN` | Administration: applications, environments, users and roles, taxonomy and workflow, templates, retention, configuration |

A grant can apply to one host application or to the whole installation. Grants can have
effective and expiry dates.

### Who needs to be set up before they can use it?

Only people who need more than `USER`. Anyone signed in through a host application is registered
on first use and can submit feedback straight away.

### How do I create the first admin?

Nobody can open Users and Roles until someone holds `AFH_ADMIN`, so the first grant is done by
SQL, connected as the product schema:

```sql
BEGIN
  afh_security_pkg.bootstrap_admin(p_subject => '<APP_USER value>', p_display_name => '<Name>');
  COMMIT;
END;
/
```

This works only while no active admin exists, and refuses afterwards (`AFH-AUTH-002`). Use the
exact `APP_USER` value the host shows for that person. After that, all grants are made on
Users and Roles (page 63).

### I granted a role and nothing changed. Why?

APEX caches authorization results for the session. The user needs to sign out of the Hub and back
in.

### Why isn't someone in the grant list?

The list shows only users who have opened the Hub at least once. Ask them to open it (pressing
Feedback is enough), then grant the role.

### How do I remove someone?

Deactivate the user on Users and Roles. A deactivated user is locked out, and their history and
tickets stay as they are. To take away only a role, end the grant or set an expiry date.

### Which pages does each role see?

| Pages | Who |
|---|---|
| 1 My Work, 2 All Feedback, 3 Application Health, 10 Ticket, 20 Submit, 50 Notifications, 51 Notification Preferences | Everyone |
| 30 Developer Workbench, 40 Releases | Developer and above |
| 60 Administration, 62 Routing and Ownership, 68 FAQ for IT | Application owner and admin |
| 61 Applications and Environments, 63 Users and Roles, 64 Taxonomy and Workflow, 65 Notification Templates, 66 Attachments and Retention, 67 Integration Health | Admin |

The navigation menu shows each user only the pages they can open. Page-level authorization is
the control, and hiding a menu entry is only a convenience.

---

## 5. Connecting a host application

### What changes in the host application?

No business logic changes. You add:

1. Three static files: `html2canvas-1.4.1.min.js`, `afh_adapter.js`, `afh_adapter.css`, with the
   two scripts listed in User Interface Attributes (html2canvas first) and the stylesheet in CSS
   File URLs.
2. Three application substitution strings: `HUB_APP_ID`, `AFH_APP_KEY`, `AFH_ENV_CODE`.
3. A Global Page region (template *Blank with Attributes*) that publishes `window.AFH_CONFIG`
   from those strings. The full snippet is in `INSTALL.md` section 7.
4. A **Feedback** entry in the navigation bar, with list item CSS class `afh-feedback-entry`.

Signed-envelope mode also installs `afh_host_pkg` in the host schema and adds two Global Page
AJAX callbacks.

### What do I register on the Hub side?

On Applications and Environments (page 61):

- **Application:** a stable upper-case *app key* (the value of `AFH_APP_KEY`), the host's APEX
  application ID, an owner, and the identity mode. In signed mode the Hub shows the shared
  secret **once**. Put it in the host's secret store.
- **Environment:** one per tier the application reports from (`DEV`, `TEST`, `PROD`, and so on).
  The code must equal the host's `AFH_ENV_CODE`. This code appears on every ticket and in every
  e-mail.

### What is the environment's base URL pattern for?

It is optional, and it guards against misconfiguration rather than attack. Set it (for example
`https://test.example.com/%`) only when one Hub serves several tiers and you want a host that was
copied with the wrong `AFH_ENV_CODE` to be refused instead of filed under the wrong environment.
It must match the address users actually type, including port and path. A mismatch shows users
`AFH-CTX-001`, with `URL_POLICY` recorded on Integration Health.

### Does the Feedback button affect the host page?

No. The Hub opens in an iframe overlay, so the host page doesn't navigate and the user's unsaved
work stays in place. If the Hub is down, the overlay shows a safe message and the host page
carries on. Without `AFH.init` the adapter does nothing at all.

### Why does the Hub have to allow framing?

The overlay loads Hub page 20 in an iframe. The Hub application allows *Embed in Frames: from
same origin*, so the host and the Hub must be served from the same origin (scheme, host and
port).

### How reliable is the screenshot?

The screenshot is drawn from the page itself (html2canvas), not taken by the operating system.
It handles normal APEX pages well. Charts drawn on canvas, frozen grid headers and very heavy
pages can come out partly blank, and the ticket then records the screenshot as `PARTIAL`. Users
can always paste or upload their own image instead. Adapter 1.0.3 captures the visible area to
keep heavy pages responsive. Adapter 1.0.4 also draws pages whose stylesheets use `color-mix()` or
another modern colour function; before it, one such colour failed the whole screenshot. From 1.0.4
a screenshot that cannot be drawn writes its cause to the browser console as `[AFH] screenshot failed`.

### How do I know which adapter version a host runs?

The adapter reports its version on every launch. Integration Health shows it per application.
`MIN_ADAPTER_VERSION` rejects adapters older than the minimum you set.

### Can the host react when a ticket is created?

Yes. The adapter fires an `afh:created` DOM event on `document`, with `detail.ticketNo` and
`detail.ticketUrl`.

---

## 6. Tickets and workflow

### What does a ticket go through?

```
New -> Under Review -> Accepted -> Planned -> In Progress -> Ready for Testing -> Resolved -> Closed
            |
            +-> More Information Needed (answering moves it back to Under Review)
```

A developer can also skip testing: **Resolve** moves a ticket from Under Review, Accepted or In
Progress straight to Resolved with a resolution note, for questions and fixes that need no
separate tester. The two-person test path stays available.

**Reject** can be used on a New ticket straight away, without Start review. It always asks for a
reason, and the reporter sees that reason.

A ticket can also end as **Duplicate**, **Rejected** or **Cannot Reproduce**. **Reopened**
brings a closed or resolved ticket back for triage. The final statuses are Closed, Duplicate,
Rejected and Cannot Reproduce.

### Who can move a ticket, and what does each step require?

Developers and above move tickets. Some transitions need facts before the Hub accepts them:

| Transition | Requires |
|---|---|
| Under Review to Accepted | Official classification |
| Accepted to Planned | A target release or a planning note |
| To In Progress | An assignee |
| In Progress to Ready for Testing | Root cause, resolution and a test request |
| Ready for Testing to Resolved or back to In Progress | A passed or failed test, recorded by the assigned tester or a developer |
| Under Review, Accepted or In Progress to Resolved (Resolve, no tester) | A resolution note |
| To More Information Needed, Rejected or Cannot Reproduce | A reason. Reject is offered from New (no review needed), Under Review, More Information Needed, Accepted and In Progress |
| To Duplicate | A master ticket and a reason |
| Reopen | A reason. The reporter or the tester can reopen a Resolved ticket, and must add evidence. Only developers or admins can reopen a ticket from a final status |

The Hub enforces these in the database (`AFH-WF-001` when refused), so no page or script can skip
them. Admins can rename statuses and change transitions on Taxonomy and Workflow (page 64).

### How does a ticket leave everyone's list?

1. A passed test moves it to **Resolved**.
2. A Resolved ticket with no activity for `AUTO_CLOSE_DAYS` (default 14) is closed automatically
   by `AFH_JOB_AUTO_CLOSE`. **This needs the job enabled.** Without it, Resolved tickets stay
   Resolved until someone closes them.
3. Closed, Rejected, Duplicate and Cannot Reproduce tickets are off every open queue.
4. `ARCHIVE_AFTER_DAYS` (default 90) after closure, the retention run can mark a ticket archived.
   An admin can also archive or unarchive a single ticket on page 66.

Closed and archived tickets can still be searched.

### What feedback types are there?

Bug, New feature, Enhancement, Usability or accessibility, Data or reporting, Performance,
Question, and General. Each type can ask its own extra questions. Bug, for example, asks for
expected result, actual result, steps and frequency. Admins maintain types, fields, categories
and classification values on page 64.

### How are tickets numbered?

`FB-` followed by a number, for example `FB-0203`. Use this number in mail, search and
conversation. Internal IDs never appear to users.

### How does a ticket find the right developer?

On submit, the Hub checks the routing rules (page 62) by application, page, type, category and
environment. If no rule matches, the ticket goes to the application owner. If there's no owner,
it goes to the `FALLBACK_OWNER_SUBJECT` user. Page 62's **Try a route** shows where a sample
ticket would land.

### How are duplicates handled?

- **While typing:** the submit form suggests similar tickets as the user types a title. The match
  scores title, description, application, page and type with weights you can configure (`DUP_*`
  settings) and includes closed and archived tickets. The user can open a suggestion, follow it,
  or press "This affects me too" instead of filing a new ticket.
- **After the fact:** a developer marks a ticket Duplicate of a master. Nothing is lost. The
  duplicate keeps its comments, attachments, captures and history, its followers and affected
  users move to the master, and searching for the duplicate's number leads to the master.

### What does "This affects me too" do?

It adds the user to the ticket's affected list and makes them a follower. It shows how widely a
problem is felt. It is not a vote and does not change official priority.

### Where do developers work?

On the **Developer Workbench** (page 30):

- a queue and a Kanban board (dragging a card makes the same checked status change as the
  buttons);
- bulk actions on selected tickets;
- a workload view across developers. A ticket in More Information Needed keeps its assignee and is
  counted as waiting on reporter;
- saved views. Personal views are available to everyone; sharing a view with the team needs
  developer or above.

**Releases** (page 40) groups tickets and their tests by target release. Application owners and
admins create and complete releases.

### Where do managers look?

**Application Health** (page 3) shows the open backlog by application, environment, page, type,
status, severity, priority, release and owner. It also shows ticket aging (0-2 days to over 90),
recently resolved and reopened tickets, and pages with repeated reports. **My Work** (page 1)
shows each person their tasks, tickets they reported, assignments, tests to run, followed tickets
and recent activity.

### What does search cover?

Ticket number, title, description, public comments, application, page, environment, type,
category, status, reporter, assignee and release. Search never reads internal notes or diagnostic
context.

### Can comments be edited?

The author can edit a public comment for `COMMENT_EDIT_WINDOW_MIN` minutes (default 15). Each
earlier version is kept, and the edit is audited. Comments are never deleted. An admin can hide
one from the timeline with `afh_comment_pkg.archive_comment`, which is also audited.

---

## 7. Notifications and e-mail

### How do notifications work?

Every material change on a ticket raises an *event*: new ticket, assignment, mention, comment,
information request and response, status change, priority change, release change, ready for
testing, test request and outcome, resolution, rejection, closure, reopening, and duplicate merge.

- **In-app:** an assignment, mention, information request or test request goes only to the person
  it is aimed at; every other event goes to the ticket's followers. The person who caused the event
  isn't notified. The bell, the Notification Center (page 50) and My Work show them.
- **E-mail:** the event's e-mail template says who gets it (see *Who gets each e-mail?*). Followers'
  mail can also be collected into a daily or weekly digest.

### Who gets each e-mail?

Each e-mail template on Notification Templates (page 65) names its recipients by role: the person
who submitted the ticket, the assignee, the owner, the person the event is about (the one assigned,
mentioned or asked), the followers, and the application's distribution list (see *How do I send new
tickets to a team's mailing list?*). A last switch keeps the person who made the change when one of
those roles names them, so a submitter gets the confirmation of their own ticket and an admin who
assigns a ticket to themselves still gets "Assigned". Open an e-mail template to change them.

| E-mail | Starting recipients |
|---|---|
| New ticket | The submitter, and the application's distribution list when one is set |
| Assigned | The assignee and the submitter |
| Resolved, Closed | The submitter, and followers whose preset includes it |
| Information requested, Test requested, Mentioned | The person asked or mentioned |
| Everything else | The person the event is about, and followers whose preset includes it |

A person named by a role gets the mail whatever their preset, unless they muted the ticket, turned
that event off, or chose In-app only. Followers get it only when their preset includes the event. A
template that is not **Active** sends nothing. When one status change also has its own e-mail
(resolved, closed, rejected, reopened ...), nobody gets a second "Status changed" mail for it.

### How do I send new tickets to a team's mailing list?

Administration > Applications and Environments > open the application > **Distribution list for
e-mail**: enter the addresses (up to 20, separated by commas) > Save. Each application has its own
list, kept in the Hub's database. Every new ticket of that application is then mailed to each
address, greeting "<application> team". An address that already gets the mail as a Hub user (the
owner, say) gets it once. While the Hub is closed to people without a role (`REPORTER_HUB_ACCESS`
= N), the list's mail has no link to the ticket, because the Hub cannot tell who is on the list.
To mail the list about other events too, open that e-mail template on Notification Templates and
switch on **The application's distribution list**. The Mail log shows these mails as
"Distribution list: <address>".

### Why did someone not get an e-mail?

Integration Health (page 67), **Mail log**, lists every e-mail of the last 14 days. A mail that was not
sent says why: the person who acted, template inactive, ticket muted, turned off by the recipient,
recipient chose In-app only, not in the recipient's preset, no e-mail address, too old to send, or sent
as the specific mail. While someone *acts as* another user, that user is the one who acted, and mail
for them goes to their real address, not to the tester.

### What are the notification presets?

Each user picks one on Notification Preferences (page 51), globally or per application. They can
also override single events.

| Preset | E-mail | Digest |
|---|---|---|
| Immediate | Every event | None |
| **Important** (default) | Assignment, mention, information request and its answer, test request, resolution, rejection, reopening | None |
| Daily digest | Only assignment, information request, test request and mention, sent immediately | Everything else, daily at `DIGEST_DAILY_HOUR` (default 06:00) |
| Weekly digest | Same as daily | Everything else, Mondays 06:00 |
| In-app only | None | None |

`DEFAULT_NOTIFY_PRESET` sets the preset for users who haven't chosen one. The preset decides the mail
a user gets as a follower; mail sent to them because of their role on the ticket ignores it, except
In-app only (see *Who gets each e-mail?*).

### Can a user miss an assignment by turning e-mail off?

No. Assignments, information requests and test requests always appear as tasks in the user's
in-app inbox and on My Work, whatever their preferences.

### What does following a ticket mean?

A follower gets that ticket's notifications, filtered through their preferences. Users follow a
ticket automatically when they submit it, comment on it, are @mentioned in it, mark it "affects
me too", or are assigned to it. They can also press **Follow** on any ticket.

### What is the difference between Unfollow and Mute?

| | Unfollow | Mute |
|---|---|---|
| Effect | Removes the user from the ticket's followers | Keeps them as a follower and silences the ticket |
| Receives | Nothing more, unless directly assigned or asked something later | No e-mail and no in-app alerts, except direct tasks (assignment, question, test request), which still appear in-app and are still mailed |
| Refused when | The user is the assignee, or has an open assignment or information request on the ticket | The user is the assignee |
| Undo | Follow again | Unmute |

Use Mute to stay on the list quietly, for example to see the ticket again under My Work, Following.
Use Unfollow to leave the ticket.

### How does e-mail actually go out?

1. The event writes a row to `AFH_NOTIFICATIONS` with state `QUEUED`. This happens in the same
   transaction as the change, so a rolled-back change sends nothing.
2. The commit starts a one-off background job that calls `APEX_MAIL.SEND` for the queued mail and
   commits. Nothing waits for a schedule, and saving a page never waits for the mail server.
3. The same job then tells APEX to deliver its mail queue to your SMTP server at once.

`AFH_JOB_MAIL_WORKER` runs every 15 seconds as a safety net. It retries, and it sends anything the
one-off job missed.

### Why does e-mail still take a minute or more?

The database had no free job slot. Both steps above run in scheduler job slots, and APEX's own
`ORACLE_APEX_BG_PROCESSES` job holds one almost all the time. Ask the DBA for `job_queue_processes`,
in the container root as well as in the PDB: with a value of 1 every other job waits. 8 or more is fine.
If the slots are free, check that `EXECUTE` on `SYS.DBMS_JOB` was not revoked (mail then waits up to 15
seconds), then look at your SMTP server.

`SENT` in the Hub means the mail was handed to APEX. Whether your SMTP server accepted it shows in
`APEX_MAIL_LOG`, and the Hub checks that log and reports relay failures on Integration Health.
A temporary failure is retried up to `MAIL_MAX_RETRIES` times (default 3), waiting 15 seconds, then 60,
then 240 between tries. After that the mail is marked failed, and an admin can retry it from Integration
Health (page 67). A mail still waiting after `MAIL_STALE_HOURS` (default 24) without a single try, for
example because mail was off or the worker was stopped, is not sent late; the Mail log shows it as too
old to send.

### What has to be in place for e-mail?

| Requirement | Who |
|---|---|
| Instance mail configured (Manage Instance, Instance Settings, Email: SMTP host, port, TLS) | APEX instance administrator |
| A network ACL letting the **APEX engine schema** (`APEX_240200` on 24.2) connect to the SMTP host. Not the Hub schema. | DBA |
| `MAIL_FROM`: a sender address your SMTP relay accepts | Admin (page 60) |
| `BASE_URL`: the bare ORDS root, for example `https://apex.example.com/ords`, with no `/r/...` | Admin |
| `FEEDBACK_APP_ID`: the Hub's application ID | Admin |
| `MAIL_ENABLED = Y`, set last | Admin |
| `AFH_JOB_MAIL_WORKER` enabled, plus the two digest jobs if anyone uses digests | Admin or DBA |
| An e-mail address on each recipient's user record | See below |

If any other application on the instance already sends mail, the first two rows are already
done.

### Where do users' e-mail addresses come from?

From the user's row in `AFH_USERS`, column `EMAIL`. Mail and digests read nothing else.

The Hub fills it on its own in only one case: someone with no address yet signs in on the Hub's
**own** login page. It then stores the APEX account's e-mail, or `APP_USER` itself when that
looks like an address.

Users who reach the Hub from a host application in the same workspace (shared-session mode)
never pass the Hub's login. They are registered the first time they open the Hub, with **no
address**. The same is true for single sign-on that passes a login name, a certificate UPN or a
SAML NameID. Users without an address are skipped for e-mail. In-app notifications still work.

Fill the addresses in one of two ways:

- **By hand:** an admin opens **Administration > Users and Roles** (page 63), clicks the user's
  name, enters the **E-mail** and saves.
- **Automatically:** a scheduled job of your own reads your directory or user-profile table and
  calls `afh_security_pkg.update_user(p_user_id, p_display_name, p_email)` for each Hub user.
  Match on `AFH_USERS.SUBJECT_CANONICAL`, which is the login in upper case.

Addresses are not case-sensitive. The Hub trims them and stores them in lower case, whichever
way they are entered, and the constraint `AFH_USERS_CK3` refuses anything else written straight
to the table. Logins are not case-sensitive either.

Your admins own the addresses. Once an address is stored, sign-in never changes or blanks it;
only page 63 (or your own job calling `update_user`) does. Saving a blank e-mail on page 63
clears it, and the next sign-in on the Hub's own login page may fill it again.

### What is in an e-mail?

The subject reads `[<Product> <ENV>] FB-0203 - <what happened>`. The body has the ticket title,
status, who acted, the application, the environment the ticket came from, a short summary and a
link. The mail asking a reporter for information contains the question, and the mail telling the
assignee that the reporter answered contains the answer. A rejection or reopening
mail contains the reason, and a resolution mail contains the resolution note. Each text is cut at
900 characters. The resolution note is mailed to the reporter and the ticket's other followers, so
write it for them. The root cause is never mailed. Restricted facts (page items, internal notes, diagnostics) are never put in mail.

### Where does the link in the mail go?

To `BASE_URL/f?p=<FEEDBACK_APP_ID>:11::::11:P11_TICKET_NO:FB-0203`. When the host application is in
another workspace and its users open a copy of the Hub there, set that copy's ID as **Hub application
ID for mail links** on the application's registration (page 610); its tickets then link to it. Page 11 (*Open Ticket*)
requires sign-in, checks that the user may view the ticket, then redirects to the ticket page with
a properly checksummed URL. Linking straight to page 10 fails with *Session state protection
violation*, because a mail built by a job has no APEX session to compute a checksum. Releases
before 1.0.58 linked to page 10 directly.

### Can we change the wording of e-mails?

Yes, on Notification Templates (page 65), per event and channel. Placeholders include
`#TICKET_NO#`, `#TITLE#`, `#STATUS#`, `#ACTOR#`, `#APPLICATION#`, `#ENVIRONMENT#`, `#SUMMARY#`,
`#LINK#`, `#RECIPIENT#` and `#ASSIGNEE#`, plus `#ITEMS#` for digests. A template an admin has edited is
never overwritten by a later install or upgrade. An inactive template sends nothing; an event with no
template at all uses a built-in plain text.

### Why do the standard templates avoid dashes and curly quotes?

Databases with a single-byte character set (for example `WE8ISO8859P1`) can't store characters
such as the em dash. They show up as `¿` in every mail. The shipped templates use plain ASCII
only, and edited templates should do the same. To check your database character set:

```sql
SELECT value FROM nls_database_parameters WHERE parameter = 'NLS_CHARACTERSET';
```

### How do I turn e-mail off?

Set `MAIL_ENABLED = N`. Nothing new is queued, the mail worker does nothing, and every
notification still appears in-app, so nothing is lost.

### A user says they got no e-mail. What do I check?

1. Their user record has an e-mail address (page 63).
2. Their preset sends that event by e-mail (page 51, or `DEFAULT_NOTIFY_PRESET`). Under
   *Important*, a plain comment or status change doesn't send mail.
3. They hadn't muted the ticket, and they weren't the person who made the change.
4. `MAIL_ENABLED = Y`, and `AFH_JOB_MAIL_WORKER` is enabled and running (page 67, Scheduler).
5. Integration Health shows no mail failure for them.
6. `APEX_MAIL_LOG` shows the relay accepted it. If it did, the problem is downstream: spam
   filtering, or the relay refusing the `MAIL_FROM` domain.

---

## 8. Data, retention and storage

### Where is the data?

All of it is in the product schema: tickets, comments, attachments (as BLOBs), captures,
notifications and audit. Back it up with the rest of the database, or on its own with
`expdp ... schemas=AFH`.

### How much space will it use?

The product was sized for a handful of applications and developers with a year of history.
Attachments dominate the space used. Attachments and Retention (page 66) shows storage by
category, and the attachment limits cap the growth per ticket.

### Does anything get deleted automatically?

Not unless you choose that. There are three retention policies:

| Policy | Action |
|---|---|
| `ARCHIVE_CLOSED` | Marks tickets archived `ARCHIVE_AFTER_DAYS` (90) after closure. Nothing is deleted |
| `PURGE_ATTACHMENTS` | Removes file contents from archived tickets older than `DEFAULT_RETENTION_DAYS` (365). The attachment record stays |
| `DELETE_TICKETS` | Permanently deletes archived tickets older than `DEFAULT_RETENTION_DAYS` |

`AFH_JOB_RETENTION` only *previews* (counts and bytes written to the run history) until you set
`RETENTION_JOB_ARMED = Y`. An admin running a policy by hand on page 66 must type the
confirmation word (`ARCHIVE` or `DELETE`). Before each deletion, an audit row is written that
survives it and names the ticket, the admin or job, and the time.

### Can a user delete a ticket?

No. Users can't delete tickets or history. An attachment can be removed only by its uploader
within the edit window, or by a developer or admin, and the removal keeps the record and audits
it.

---

## 9. Operations and troubleshooting

### Which scheduler jobs are there, and which do we enable?

The installer creates all six **disabled**.

| Job | Schedule | Enable |
|---|---|---|
| `AFH_JOB_HANDOFF_PURGE` | Hourly | Always. Removes expired launch handoffs |
| `AFH_JOB_AUTO_CLOSE` | Daily 01:00 | Always. Closes Resolved tickets after `AUTO_CLOSE_DAYS` |
| `AFH_JOB_MAIL_WORKER` | Every 15 seconds | When mail is on |
| `AFH_JOB_DAILY_DIGEST` | Daily 06:00 | When mail is on |
| `AFH_JOB_WEEKLY_DIGEST` | Monday 06:00 | When mail is on |
| `AFH_JOB_RETENTION` | Daily 02:00 | Once a retention policy is agreed. It previews until armed |

```sql
BEGIN
  DBMS_SCHEDULER.enable('AFH_JOB_HANDOFF_PURGE');
  DBMS_SCHEDULER.enable('AFH_JOB_AUTO_CLOSE');
END;
/
```

Page 60 lists the jobs and their state. Page 67 links to job management.

### Where do I look first when something is wrong?

**Integration Health** (page 67). It shows, per application, recent launches and captures, refused
launches with their reason, mail failures with a Retry action, scheduler status and the mail
configuration. Behind it:

| Table or view | Holds |
|---|---|
| `AFH_INTEGRATION_EVENTS` | Launches, captures and mail outcomes, with a safe reason code |
| `AFH_AUDIT_EVENTS` | Who changed what and when |
| `AFH_V_MAIL_FAILURES` | Mail that failed permanently |
| `APEX_MAIL_QUEUE`, `APEX_MAIL_LOG` | APEX's own view of mail delivery |
| `USER_SCHEDULER_JOB_RUN_DETAILS` | Job runs and errors |

### What do the error codes mean?

Users see a short message with a code. Stack traces and SQL never reach them.

| Code | Meaning | Usual cause |
|---|---|---|
| `AFH-AUTH-001` | No trusted identity | The Hub's authentication isn't attached, or the session cookie name differs from the host's |
| `AFH-AUTH-002` | Permission denied | Missing role. After a grant, sign out and in again |
| `AFH-CTX-001` | Launch invalid | Expired, replayed, wrong session, unregistered application or environment, URL pattern. The reason is on page 67 |
| `AFH-CTX-002` | Partial context | Some of the capture failed. The ticket is still filed |
| `AFH-CTX-003` | Unsupported contract | The host adapter is older than `MIN_ADAPTER_VERSION`, or the contract version differs |
| `AFH-UPL-001` | File type refused | Extension not in `ATTACH_ALLOWED_EXT`, or a blocked type |
| `AFH-UPL-002` | Too large | Over the per-file or per-ticket limit |
| `AFH-WF-001` | Transition refused | A required fact is missing (see section 6), or the role is too low |
| `AFH-LOCK-001` | Changed by someone else | Reload the ticket and try again |
| `AFH-VAL-001` | Input validation | The message says which field |
| `AFH-MAIL-001` | Mail delivery failed | See section 7 |
| `AFH-SRCH-001` | Search unavailable | Recorded on Integration Health. Duplicate suggestions return nothing rather than fail |
| `AFH-SYS-002` | Append-only violation | Something tried to change audit history |
| `AFH-INS-005` | Installer refused | The schema holds a different product version. Use the upgrade scripts |

### Users get "Session state protection violation" from a mail link

The mail was sent by a release before 1.0.58, which linked straight to page 10. Install 1.0.58 or
later. New mail links go through page 11. Links in mail that was already sent still point at
page 10, so open the ticket number from All Feedback instead.

### Digest mail never arrives

In bundles downloaded before 2026-11-09, the two digest jobs had a broken action and failed on
every run (`PLS-00201: identifier 'DAILY' must be declared` in
`USER_SCHEDULER_JOB_RUN_DETAILS`). Immediate mail was not affected. Re-run `install.sql` from a
current bundle: it corrects the action on the existing jobs and leaves their schedule and enabled
state alone. Digest items queued in the meantime go out on the next run.

### Mail shows `¿` characters

The templates came from a release before 1.0.58, or an admin edited a template and typed a
non-ASCII character. Re-run the 1.0.58-or-later database install to refresh the shipped
templates, and remove dashes and curly quotes from any edited ones (section 7).

### The overlay shows the Hub's own sign-in page

The Hub isn't accepting the host's session. Check that the Hub's current authentication scheme
uses the host's session cookie name. This happens after every application import until the scheme
is re-attached (section 2).

### A health check I can script

```sql
-- 1. No invalid product objects (expect 0)
SELECT COUNT(*) FROM user_objects
 WHERE status = 'INVALID' AND object_name NOT LIKE 'AFH\_TEST\_%' ESCAPE '\';

-- 2. Jobs enabled and their last run
SELECT job_name, enabled, state, last_start_date, failure_count
  FROM user_scheduler_jobs ORDER BY job_name;

-- 3. Mail waiting or failed in the Hub
SELECT channel_code, state_code, COUNT(*)
  FROM afh_notifications GROUP BY channel_code, state_code;

-- 4. Refused launches in the last 7 days, by reason
SELECT safe_detail, COUNT(*) FROM afh_integration_events
 WHERE result_code = 'FAILED' AND event_at > SYSTIMESTAMP - INTERVAL '7' DAY
 GROUP BY safe_detail;
```

---

## 10. Branding and customization

### Can we put our name and colors on it?

Yes, without touching the theme. `PRODUCT_NAME`, `BRAND_LOGO_URL`, `BRAND_PRIMARY_COLOR` and
`BRAND_ACCENT_COLOR` on page 60 drive the header, page titles, colors and mail subjects.

### What else can admins change without a developer?

| Area | Page |
|---|---|
| Feedback types, their fields, categories, severity, priority and impact values | 64 |
| Workflow status names and permitted transitions | 64 |
| Routing rules and application ownership | 62 |
| Mail templates | 65 |
| Attachment types and limits, retention periods, archiving | 66 |
| All other settings in `AFH_INSTALL_CONFIG` | 60 |

The installer and upgrades never overwrite these changes.

### Can the Hub be made simpler for end users?

Yes. Three settings on page 60 each switch one feature off for everyone, administrators
included. Each is `Y` or `N`. A new install and every upgrade start with `Y`, and an upgrade keeps
a value you changed.

| Setting | With `N`, nobody sees | What still happens |
|---|---|---|
| `FOLLOW_ENABLED` | Follow and Unfollow on a ticket, the Following list and count on My Work, follower counts, "Notify me about this ticket" on Submit Feedback | People still follow their own tickets without seeing it: the reporter, the assignee, anyone who comments or is @mentioned, the tester, and the reporter of a duplicate merged into the ticket. They keep getting its notifications. |
| `NOTIFY_PREFS_ENABLED` | Mute and Unmute, the Preferences button, and page 51 (it refuses entry) | Everyone is notified by the install default, `DEFAULT_NOTIFY_PRESET`. Mutes, presets and per-event choices made earlier are ignored, not deleted. |
| `AFFECTED_ENABLED` | "This affects me too" and its undo on a ticket, the affected-users count, "I'm affected too" on Submit Feedback | Submit Feedback still lists similar tickets while the user types, each with a link to open it (no link for users the Hub is closed to, see below). |

The server refuses a switched-off action as well (error `AFH-AUTH-002`, "This feature is
switched off in this Hub."), so a hidden button cannot be used by a direct call.

Set a value back to `Y` and the feature returns for everyone, with every follow, mute, preset and
affected mark as it was.

### Can people send feedback without using the Hub?

Yes. Set `REPORTER_HUB_ACCESS` to `N` on page 60 (Release 1.0.86 and later). Then a user who is not
a tester, developer, application owner or administrator on any application:

- sends feedback with the Feedback button in their own application, as before (page 20);
- is refused by every other Hub page (My Work, All Feedback, Application Health, a ticket,
  Notifications), with the message "The Feedback Hub is not open to you. Send feedback with the
  Feedback button in your application; you will get e-mail about it.";
- sees no menu, and no "Open ticket" or "Open" buttons on page 20;
- gets the same e-mails as before, without the "Open the ticket:" line and link;
- is never asked for more information: their tickets do not offer "Request information", and the
  Hub refuses it with "The person who reported this ticket cannot open the Feedback Hub, so they
  cannot answer a request for information there. Contact them directly."

Testers keep the Hub, because they record test results on the ticket. An administrator acting as
another user keeps it too, so they can switch back; acting as someone does not open the Hub to a user
who would not otherwise have it. A ticket already waiting for more information when you switch to
`N` can still be moved on (resume, resolve or reject). Set it back to `Y` and everyone has the Hub
again, "Request information" included.

### Is there an "AI Recommends" panel?

A preview of one exists behind the build option `AI_PREVIEW`, which ships set to *Exclude*. Leave
it excluded. It is not part of this release and calls no AI service.

### Where do I report a problem with the product itself?

Through whoever supplied your installation. Releases, release notes and checksums are at
https://github.com/praveensehgal/apex-feedback-hub/releases.
