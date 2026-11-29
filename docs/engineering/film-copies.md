# One film, two kino.pub cards (3D and flat)

kino.pub files the 3D encoding of a film as its **own item**: «Зеленый Фонарь 3D» (#11146,
`type: 3d`) next to «Зеленый Фонарь» (#3348, `type: movie`), both kinopoisk 406294 / imdb
tt1133985. Search showed both cards; each page knew nothing of the other (Sasha, 2026-11-29:
match them, show them as versions of one title page, no duplicate in search).

## Matching rule

Two kino.pub cards are **copies of one film** when all of these hold:

1. Neither is episodic (`serial`, `docuserial`, `tvshow`). Series are never grouped: kino.pub
   has no 3D series, and two series cards with one id are a data error, not editions.
2. One is 3D (`type: 3d` or a `3d` subtype) and the other is not. Two flat cards with one id
   (a separate director's cut card, a re-upload) are **not** grouped yet: there is no honest
   label for the second one, and a hidden card with no way back is worse than a duplicate.
3. The ids agree: same kinopoisk id or same imdb id, and **no id that differs** (kp equal but
   imdb different is a data error: two cards stay). Remakes always differ here
   (Total Recall 1990 / 2012 have different kp and imdb ids).
4. Only when neither card carries any external id: same title without "3D", case and
   punctuation, and the same year (`MediaItem.filmIdentity`'s fallback). A remake has another
   year; a same-name different film without ids in the same year is the accepted risk.

Different **cuts inside one card** (Amadeus, `subtype: multi`, several `videos`) were already
versions; this adds the copy that lives in another card to the same list.

## Where grouping happens

- **The worker already groups them.** `title_key` holds every kino.pub id of a title, so
  `GET /v1/title?any=kinopub:3348` answers `watch: [{kinopub 3348}, {kinopub 11146}]`
  (checked live 2026-11-29, also The Lego Movie 7319 + 9072). The worker is the source of
  "which other cards" for the title page — a list from kino.pub search would cost a request
  per page and still miss cards whose title differs («Лего. Фильм 3D» vs «ЛЕГО Фильм»).
- **The client checks and attaches.** The page fetches each sibling's details from kino.pub
  (its videos, files and watch state are kino.pub's, per card) and keeps only those that pass
  the rule above (`MediaItem.isOtherCopy(of:)`): the worker's grouping is not trusted blindly,
  since a manual key or a bad kp id could join two films.
- **Lists collapse on the client.** Search and catalogue answers come straight from kino.pub,
  so one card per film is decided there, over everything loaded so far
  (`collapsing3DCopies`). The flat copy represents the film, except in a list filtered to 3D.
  The pair a list hid is remembered for the session (`FilmCopies`), so the page still finds the
  hidden card when the worker does not know it yet (a card newer than D1).

## On the title page

The other card's videos become `PlaybackVariant`s carrying **their own card's id**
(`mediaId`), so watch progress, marks and Continue Watching go to that card, as the player
already does for any version. `MediaItem.otherCopies` holds them; `playbackVariants` lists the
page's own videos first, then the copies, so a film with a 3D copy is a multi-version film:
one Play opens «Выберите версию» with «2D» and «3D», and the Versions rail shows both. Labels
are the format, plus the video's own name when kino.pub gave one («3D · Театральная версия»).

Not done on purpose (Asana): a "3D" chip on the flat card that stands for both, flat-flat
copies, series, and the hidden card's own Continue Watching entry pointing at the flat page.
