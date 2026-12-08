import os, sys, datetime, json
root = sys.argv[1]
def at(m, d, h, mi=0):
    return datetime.datetime(2026, m, d, h, mi).astimezone().isoformat(timespec='seconds')
notes = [
 ("", "Lisbon Trip", (11,21,21,10), """Booked nothing yet, but it's decided: Lisbon in January with [[Maya Iyer]].

Things I want:
- the tram up to Alfama at sunrise
- a whole afternoon at the market
- a day trip, maybe [[Porto Day Trip]] if the trains work out

📍 [Time Out Market, Lisbon](https://maps.apple.com/?ll=38.7069,-9.1458&q=Time%20Out%20Market)

Everything else goes in [[Packing List]].

#travel/lisbon"""),
 ("", "Packing List", (11,23,18,40), """For [[Lisbon Trip]].

- [ ] the good walking shoes
- [ ] film camera + two rolls
- [ ] adapter (Type F)
- [x] passport, checked twice

#travel #lists"""),
 ("", "Coffee with Maya", (11,24,10,5), """Long coffee with [[Maya Iyer]]. She's in for [[Lisbon Trip]], and she had the best idea for the journaling app, see [[Side Project Ideas]].

Ran there and back. Legs are dead, head is clear.

#running #mood/pleasant"""),
 ("", "Side Project Ideas", (11,25,23,15), """Dumping everything before it evaporates.

1. A journal that *feels* like paper but links like a wiki → [[Drift Roadmap]]
2. Habit tracker that's just tags, no app-inside-an-app
3. Something with [[Kabir Sethi]]'s photo archive

Rule: one at a time.

#ideas"""),
 ("", "Drift Roadmap", (11,26,22,0), """Picked idea 1 from [[Side Project Ideas]].

**Now:** writing feels good, sidebar, search
**Next:** moods and habits as tags
**Later:** iPhone, widgets

Reading [[Reading Notes — Deep Work]] for the focus part of this.

#work/drift #reading #mood/slightly-pleasant"""),
 ("", "Reading Notes — Deep Work", (11,27,21,30), """> Clarity about what matters provides clarity about what does not.

Four rules, the one that stuck: *schedule every minute*. Trying it for [[Drift Roadmap]] work blocks.

#books #reading"""),
 ("", "Things I'm Grateful For", (11,28,22,45), """- [[Maya Iyer]] saying yes without thinking
- [[Lena Park]] dragging me out on runs
- the radiator finally working

#gratitude #running #mood/pleasant"""),
 ("", "Rainy Sunday", (11,29,16,20), """Rain all day. Did nothing and it was fine. Ten minutes of sitting still, then soup.

#meditate #mood/neutral"""),
 ("", "Bad Sleep Again", (11,30,7,50), """Three hours, maybe. Phone in the other room from tonight.

#health #mood/unpleasant"""),
 ("", "Run by the River", (12,1,8,15), """6 km with [[Lena Park]] along the river. First time it didn't feel like punishment.

#running #mood/very-pleasant"""),
 ("", "Dinner with Kabir", (12,2,22,30), """[[Kabir Sethi]] cooked. Talked about the photo archive thing from [[Side Project Ideas]], and he might join the [[Lisbon Trip]] for a weekend.

#mood/pleasant"""),
 ("", "Weekly Review", (12,3,21,0), """**Good:** [[Run by the River]], [[Dinner with Kabir]], shipped the sidebar for [[Drift Roadmap]]
**Not good:** [[Bad Sleep Again]]
**Next week:** fewer tabs, more walks.

#review #meditate #reading #running"""),
 ("", "Gift Ideas", (12,4,13,10), """- Mum: the blue scarf from the market
- Dad: that bread book
- Me: nothing, I said so

#lists"""),
 ("", "Flight Booked", (12,5,20,5), """It's real. Flights booked for the [[Lisbon Trip]], 14 to 21 Jan. Told [[Maya Iyer]], started the [[Packing List]].

#travel/lisbon #running #mood/very-pleasant"""),
 ("", "Quiet Evening", (12,6,22,40), """Tired in a flat way. Sat for ten minutes, wrote this, going to bed early.

#meditate #reading #mood/slightly-unpleasant"""),
 ("People", "Maya Iyer", (11,20,12,0), """Friend from college. Coming on the [[Lisbon Trip]].

- 2026-11-24 10:05 — loves the idea of a paper-feeling journal"""),
 ("People", "Kabir Sethi", (11,20,12,1), """Photographer, huge archive of film scans. Maybe a project together, see [[Side Project Ideas]]."""),
 ("People", "Lena Park", (11,20,12,2), """Running buddy. Sunday river loop."""),
 ("Habits", "Running", (11,20,12,3), """Goal: 3 times a week, any distance.

Favourite route is in [[Run by the River]]. Running with [[Lena Park]] makes it stick."""),
 ("Habits", "Reading", (11,20,12,4), """20 pages before bed.

Now: [[Reading Notes — Deep Work]]"""),
 ("Habits", "Meditate", (11,20,12,5), """Ten minutes, eyes closed, no app."""),
]
made, skipped = [], []
for folder, name, (m,d,h,mi), body in notes:
    dirp = os.path.join(root, folder) if folder else root
    path = os.path.join(dirp, name + ".md")
    rel = os.path.join(folder, name + ".md") if folder else name + ".md"
    if os.path.exists(path):
        skipped.append(rel); continue
    os.makedirs(dirp, exist_ok=True)
    stamp = at(m,d,h,mi)
    with open(path, "x", encoding="utf-8") as f:
        f.write(f"---\ncreated: {stamp}\nupdated: {stamp}\n---\n{body}\n")
    made.append(rel)
print(json.dumps({"made": made, "skipped": skipped}, ensure_ascii=False, indent=0))
