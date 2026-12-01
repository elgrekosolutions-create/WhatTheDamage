## 1.5.0
- Paladin seals: seal damage (Righteousness, Fury, Command) is added to auto-attacks and weapon strikes,
  learned per seal from the damage meter.
- Paladin Judgement is predicted from the active seal (Righteousness, Fury, Command damage), and Judgement of
  the Crusader adds its Holy damage bonus to your Holy hits on the judged target.
- Holy Strike (and other "% weapon damage" strikes) use the right share of your weapon hit; they no longer
  teach a far too low weapon hit. Existing paladin melee weapon data learned from them is reset once.
- Melee auto-attack prediction no longer disappears when auto-attack is started from range or a swing goes
  unseen: it shows as due now until the next hit resyncs it.

