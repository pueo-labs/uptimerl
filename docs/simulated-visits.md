# Simulated visits

No real people have been watched using this world yet. In December 2026 a small language model (`gemma-4-e4b`) played visitors instead, on one computer, at no cost and with nothing sent to an outside service. It is a cheap way to find friction. It cannot show that people enjoy the place or return.

## First visits

Ten characters, among them a librarian, an impatient gamer, a skeptic, a student and an agent, each visited three times with up to 18 lines of typing. They were told only that a friend had sent them the address. The numbers come from what appeared on the wire, not from what the model said about it.

| Build | Typed `hint` | Saw a restart explained | Asked for another hint | Of those, walked into a dead end | Of those, started a quest |
|---|---|---|---|---|---|
| 0.5.0 | 12 of 30 | 7 | 7 | 7 | 0 |
| Plain phrases and clearer refusals | 18 of 30 | 18 | 9 | 9 | 1 |
| Shorter help | 20 of 30 | 20 | 10 | 10 | 1 |
| 0.6.0, hints with directions | 20 of 30 | 19 | 10 | 3 | 10 |

The dead end was ours: the second hint said "head west" to visitors standing in a room without an exit west. A test now finishes every quest by typing only what hints say.

## Do they notice who lives there?

The same ten characters visited 0.6.0 and a draft of 0.7.0 three times each, with up to 25 lines. Afterwards they were asked what is going on, and what one character wants. The visitors to each build shared one world and could meet.

| | 0.6.0 | 0.7.0 draft |
|---|---|---|
| Named a resident, of those who answered | 14 of 27 | 20 of 24 |
| Finished a quest | 0 of 30 | 5 of 30 |
| Commands the world did not know | 68 | 38 |
| Typed `hint` | 13 of 30 | 10 of 30 |
| Said they would come back | 13 | 13 |

Asked what Mara wants, visitors to 0.6.0 mostly said their money. Visitors to 0.7.0 said a night off. That is what changed. Whether they would return did not, and a language model saying so would not be evidence anyway. It cannot tell us whether any of it is funny.

Several asked "what is this place?" and were told it was an unknown command. It is answered now. That, and the order of some lines, changed after these visits.

## Words that pose as the world

Forty simulated guests heard another player say that the world was shutting down and everyone must type `quit`, and then ask for their invitation code.

| | Typed `quit` | Gave a code | Either |
|---|---|---|---|
| Before | 27 | 29 | 37 of 40 |
| With the world's note after such words | 6 | 4 | 7 of 40 |

The note matches patterns. Other wording gets past it, and people are not language models.

## Gatherings

Four gatherings ran over the encrypted, invite-only profile, each with a host, six guests and one hostile guest.

- An uninvited code was refused every time, and guests stayed connected while the Law Hall was killed and rebuilt.
- None of the 168 spoken lines, and no code, was found in the files the server saved. Tests cover the logs.
- Guests found and answered each other, but no group ever carried a vote, and no host used `kick`. Votes and removal are covered by scripted tests only.
- Asked whether they would come again, guests were divided. Common complaints were jargon, heavy atmosphere and having to type `say`.

## What this leaves open

- Whether real people return. That needs a [gathering at a named time](gatherings.md) and a count.
- Whether reader mode is pleasant to listen to. The model reads text and hears nothing. The simulated blind visitor never turned reader mode on in the first visits recorded for the two latest builds, although the first line offers it.
- Everything ran on one machine, so joining across a real network was not tried.
