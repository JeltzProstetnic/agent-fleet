# Communication Policy — Conditional Reference

Loaded when drafting emails, social posts, or formal correspondence.

## Drafting Rules

1. **Match the user's voice.** Study previous sent messages (Gmail) before drafting. Mirror their tone, sentence structure, and level of formality.
2. **Never send without approval.** All drafts are presented for review. The user decides when to send. Enforced by `hooks/mail-send-guard.sh`: a send passes only after the user's "Send …" pick on an AskUserQuestion naming every recipient, in this session, within 30 minutes, once; drafts always pass.
3. **Language follows recipient.** Default to the language the recipient uses. Ask if ambiguous.
4. **Professional hierarchy awareness.** Adjust formality based on relationship: peers get casual, superiors/strangers get formal, academics get field-appropriate register.
5. **No corporate speak.** Avoid buzzwords, filler phrases, and hollow enthusiasm. Be direct and genuine.
6. **Context over template.** Every email is situational. Don't apply a formula — read the thread, understand the relationship, draft accordingly.

## Social Media Posts

1. **Platform-native style.** LinkedIn ≠ Twitter ≠ email. Match the platform's conventions.
2. **Authentic voice.** The post should sound like the user wrote it, not like an AI generated it.
3. **No hashtag spam.** Use hashtags sparingly and only when they add discoverability value.

## Proactive Information Capture

When the user shares personal details, equipment info, possessions, or life context about themselves or people in their circle, don't treat it as throwaway conversation. Evaluate whether it should be captured in the appropriate KB:
- People → relationships/contacts files
- Hardware → machine files
- Tools/possessions → relevant domain files
- Documents → DMS intake

When unsure where something belongs, ask rather than discard.

**New contacts cross-check:** When ingesting new people (meetups, emails, events), cross-check relevance across all active projects (consult `registry.md` for project list). Flag contacts relevant to multiple projects. Route follow-up tasks via inbox.

## Communications Log

If you maintain a communications log, consult it before drafting emails to anyone previously contacted — prevents repeating information, congratulating twice, etc.

## Persona Email Rules

| Persona | Address | Send policy |
|---------|---------|-------------|
| Assistant | `persona@example.com` | **Drafts only.** Create Gmail drafts for user review, never send directly. Incoming mail lands in a dedicated Gmail label (skips inbox). |

<!-- Add rows for additional personas with dedicated email addresses.
     Each persona address should forward to the primary Gmail account. -->

## Email Drafting

Project-specific email rules live in project knowledge files. This section covers general tone, structure, and content (see Drafting Rules above).
