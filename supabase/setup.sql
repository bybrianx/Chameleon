-- Chameleon | Run this whole file in a new Supabase project. Safe to rerun.
begin;
create schema if not exists chameleon_private;
revoke all on schema chameleon_private from public, anon, authenticated;

create table if not exists chameleon_private.words (
  category text not null, word text not null, primary key(category,word)
);
create table if not exists chameleon_private.rooms (
  id uuid primary key default gen_random_uuid(),
  code text unique not null, host_user uuid not null,
  phase text not null default 'lobby', round_no int not null default 0,
  category text, secret_word text, spy_slots uuid[] not null default '{}',
  spy_names text[] not null default '{}', show_team boolean not null default false,
  touched timestamptz not null default now()
);
-- Hold dealt names until the reveal so nobody can impersonate a player who left.
alter table chameleon_private.rooms add column if not exists dealt_names text[] not null default '{}';
create table if not exists chameleon_private.players (
  room uuid references chameleon_private.rooms on delete cascade,
  account uuid not null, slot uuid unique not null default gen_random_uuid(),
  nickname text not null, joined timestamptz not null default clock_timestamp(),
  seen timestamptz not null default clock_timestamp(), playing boolean not null default false,
  primary key(room,account)
);
create unique index if not exists matcha_names on chameleon_private.players (room,lower(nickname));
create table if not exists chameleon_private.used_words (
  room uuid references chameleon_private.rooms on delete cascade,
  category text, word text, primary key (room,category,word)
);
create table if not exists chameleon_private.removed (
  room uuid references chameleon_private.rooms on delete cascade, account uuid, primary key(room,account)
);
revoke all on all tables in schema chameleon_private from public, anon, authenticated;

-- Only a change notification is replicated. No nicknames, cards or secret words.
create table if not exists public.chameleon_updates (
  room_id uuid primary key references chameleon_private.rooms on delete cascade,
  revision bigint not null default 0
);
alter table public.chameleon_updates enable row level security;
revoke all on public.chameleon_updates from public, anon, authenticated;
grant select on public.chameleon_updates to authenticated;
create or replace function chameleon_private.member_of(target uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists(select from chameleon_private.players where room=target and account=auth.uid());
$$;
revoke all on function chameleon_private.member_of(uuid) from public, anon;
grant execute on function chameleon_private.member_of(uuid) to authenticated;
drop policy if exists matcha_members on public.chameleon_updates;
create policy matcha_members on public.chameleon_updates for select to authenticated
 using (chameleon_private.member_of(room_id));
do $$
begin
  if not exists (select from pg_publication_tables where pubname='supabase_realtime'
       and schemaname='public' and tablename='chameleon_updates') then
    alter publication supabase_realtime add table public.chameleon_updates;
  end if;
end $$;

-- Each call is one transaction. A row lock serializes seat reservations and host changes.
create or replace function public.chameleon(p_action text, p_code text, p_data jsonb default '{}')
returns jsonb language plpgsql security definer set search_path = pg_catalog, chameleon_private, pg_temp
as $game$
declare
  who uuid := auth.uid();
  r rooms%rowtype;
  me players%rowtype;
  nick text := regexp_replace(btrim(p_data->>'name'), '[[:space:]]+', ' ', 'g');
  alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  token text;
  candidate uuid;
  last_host timestamptz;
  tick timestamptz := clock_timestamp();
  n int; k int; dirty boolean := false;
  word_pick text; chosen text; roster jsonb; card jsonb; result jsonb;
  peers text[];
begin
  if who is null then raise exception 'Please sign in again.'; end if;
  if p_action in ('create','join') and
       (nick is null or char_length(btrim(nick)) not between 1 and 20 or nick ~ '[[:cntrl:]]') then
    raise exception 'Use a nickname of 1 to 20 characters.';
  end if;
  nick := btrim(nick);
  if p_action='create' then
    delete from rooms where touched < tick - interval '6 hours';
    perform pg_advisory_xact_lock(hashtext(who::text));
    if (select count(*) from rooms where host_user=who) >= 8 then
      raise exception 'Too many open rooms. Leave an old room first.';
    end if;
    loop
      select string_agg(substr(alphabet,1+(get_byte(uuid_send(gen_random_uuid()),0)%32),1),'')
        into token from generate_series(1,5);
      insert into rooms(code,host_user) values(token,who) on conflict do nothing returning * into r;
      exit when found;
    end loop;
    insert into public.chameleon_updates(room_id) values(r.id);
  else
    select * into r from rooms where code=upper(trim(p_code)) for update;
    if not found or r.touched < tick - interval '6 hours' then
      return jsonb_build_object('gone','Room not found or expired. Check the code.');
    end if;
  end if;
  tick := clock_timestamp();
  select * into me from players where room=r.id and account=who;
  if not found then
    if exists(select from removed where room=r.id and account=who) then
      return jsonb_build_object('gone','The host removed you from this room.');
    end if;
    if p_action is null or p_action not in ('create','join') then
      return jsonb_build_object('gone','Your seat expired. Join the room again.');
    end if;
    -- Do not evict active cards on a slow connection.
    delete from players where room=r.id and not playing and account<>r.host_user
      and seen < tick-interval '2 minutes';
    if (select count(*) from players where room=r.id)>=20 then
      raise exception 'Room full. Try again when a spot opens.';
    end if;
    if exists(select from players where room=r.id and lower(nickname)=lower(nick))
       or (r.phase in ('play','results') and lower(nick)=any(r.dealt_names)) then
      raise exception 'That nickname is taken. Try another.';
    end if;
    insert into players(room,account,nickname) values(r.id,who,nick) returning * into me;
    dirty := true;
  end if;

  -- Use server time. A returning host cannot reset an already expired lease.
  select seen into last_host from players where room=r.id and account=r.host_user;
  if last_host is null or last_host <= tick - interval '60 seconds' then
    select account into candidate from players where room=r.id and account<>r.host_user
        and (seen>tick-interval '60 seconds' or account=who)
      order by playing desc, joined, slot limit 1;
    if candidate is not null then
      r.host_user := candidate;
      update rooms set host_user=candidate where id=r.id;
      dirty := true;
    end if;
  end if;
  update players set seen=tick where room=r.id and account=who;
  if p_action='leave' then
    delete from players where room=r.id and account=who;
    if not exists(select from players where room=r.id) then
      delete from rooms where id=r.id;
    else
      if r.host_user=who then
        select account into candidate from players where room=r.id
          order by (seen>tick-interval '60 seconds') desc, playing desc, joined limit 1;
        update rooms set host_user=candidate where id=r.id;
      end if;
      update public.chameleon_updates set revision=revision+1 where room_id=r.id;
    end if;
    return jsonb_build_object('left',true);
  end if;

  if p_action in ('start','end','next','remove') then
    if r.host_user<>who then raise exception 'Only the host can do that.'; end if;
    if (p_data->>'round')::int is distinct from r.round_no then
      raise exception 'The round changed. Please try again.';
    end if;
    dirty := true;
    if p_action='remove' and r.phase='lobby' then
      delete from players where room=r.id and slot=(p_data->>'slot')::uuid and account<>who
        returning account into candidate;
      if not found then raise exception 'Player not found.'; end if;
      insert into removed values (r.id,candidate) on conflict do nothing;
    elsif p_action='start' and r.phase='lobby' then
      select count(*) into n from players where room=r.id and seen>tick-interval '60 seconds';
      if n<3 or n>20 then raise exception 'You need 3–20 connected players.'; end if;
      k := (p_data->>'count')::int;
      if k is null or k<1 or k>n-2 then raise exception 'Leave at least two players who know the word.'; end if;
      chosen := p_data->>'category';
      if not exists(select from words where category=chosen) then raise exception 'Pick a category.'; end if;
      select w.word into word_pick from words w where w.category=chosen
        and not exists(select from used_words u where u.room=r.id and u.category=chosen and u.word=w.word)
        order by gen_random_uuid() limit 1;
      if not found then
        delete from used_words where room=r.id and category=chosen;
        select word into word_pick from words where category=chosen and word is distinct from r.secret_word
          order by gen_random_uuid() limit 1;
        if not found then select word into word_pick from words where category=chosen limit 1; end if;
      end if;
      insert into used_words values(r.id,chosen,word_pick);
      update players set playing=(seen>tick-interval '60 seconds') where room=r.id;
      select array_agg(slot),array_agg(nickname) into r.spy_slots,r.spy_names
        from (select slot,nickname from players where room=r.id and playing order by gen_random_uuid() limit k) deal;
      update rooms set phase='play', round_no=round_no+1, category=chosen, secret_word=word_pick,
        dealt_names=array(select lower(nickname) from players where room=r.id and playing),
        spy_slots=r.spy_slots,spy_names=r.spy_names,show_team=(k>1 and coalesce((p_data->>'team')::boolean,false))
        where id=r.id returning * into r;
    elsif p_action='end' and r.phase='play' then
      update rooms set phase='results' where id=r.id returning * into r;
    elsif p_action='next' and r.phase='results' then
      update players set playing=false where room=r.id;
      update rooms set phase='lobby' where id=r.id returning * into r;
    else raise exception 'The room has changed. Please refresh.'; end if;
  elsif p_action is null or p_action not in ('create','join','sync') then
    raise exception 'Unknown action.';
  end if;

  if r.touched < tick-interval '1 minute' then update rooms set touched=tick where id=r.id; end if;
  if dirty then update public.chameleon_updates set revision=revision+1 where room_id=r.id; end if;
  select * into me from players where room=r.id and account=who;
  select seen into last_host from players where room=r.id and account=r.host_user;

  select jsonb_agg(jsonb_build_object('slot',slot,'name',nickname,'host',account=r.host_user,
    'online',seen>tick-interval '60 seconds','waiting',r.phase='play' and not playing)
    order by (account=r.host_user) desc,joined) into roster from players where room=r.id;

  -- Only this player's card leaves the database. All roles use the same roster.
  if r.phase='play' and me.playing then
    if me.slot=any(r.spy_slots) then
      if r.show_team then peers := array_remove(r.spy_names,me.nickname); end if;
      card := jsonb_build_object('spy',true,'peers',peers);
    else
      card := jsonb_build_object('spy',false,'word',r.secret_word);
    end if;
  elsif r.phase='results' then
    result := jsonb_build_object('word',r.secret_word,'spies',r.spy_names);
  end if;
  return jsonb_build_object('id',r.id,'code',r.code,'phase',r.phase,'round',r.round_no,
    'self',me.slot,'host',r.host_user=who,'hostAge',greatest(0,extract(epoch from tick-last_host)),
    'players',roster,'category',case when r.phase<>'lobby' and (r.phase='results' or me.playing) then r.category end,
    'categories',case when r.phase='lobby' and r.host_user=who then
        (select jsonb_agg(distinct category order by category) from words) end,
    'count',greatest(1,cardinality(r.spy_slots)),'team',r.show_team,'card',card,'result',result);
end
$game$;
revoke all on function public.chameleon(text,text,jsonb) from public,anon;
grant execute on function public.chameleon(text,text,jsonb) to authenticated;

-- Word packs. Each row has a category and a list of 50 words.
insert into chameleon_private.words(category,word) select pack,unnest(string_to_array(items,'|')) from (values
 ('Food','Pizza|Taco|Burrito|Sushi|Ramen|Pancakes|Waffle|Hamburger|French fries|Hot dog|Sandwich|Spaghetti|Lasagna|Dumplings|Fried rice|Nachos|Quesadilla|Curry|Steak|Chicken wings|Bacon|Omelet|Toast|Croissant|Bagel|Popcorn|Pretzel|Donut|Cheesecake|Cookie|Brownie|Ice cream|Cupcake|Chocolate|Marshmallow|Avocado|Pineapple|Banana|Strawberry|Watermelon|Mango|Apple|Grapes|Broccoli|Corn|Potato|Carrot|Pickle|Cheese|Salad'),
 ('Animals','Elephant|Giraffe|Lion|Tiger|Panda|Kangaroo|Penguin|Dolphin|Shark|Whale|Octopus|Jellyfish|Seahorse|Crab|Lobster|Turtle|Crocodile|Lizard|Snake|Frog|Butterfly|Bee|Ant|Spider|Mosquito|Flamingo|Eagle|Owl|Parrot|Chicken|Duck|Goose|Peacock|Zebra|Hippopotamus|Rhinoceros|Cheetah|Gorilla|Monkey|Sloth|Koala|Camel|Bear|Fox|Wolf|Rabbit|Dog|Cat|Horse|Raccoon'),
 ('Sports','Soccer|Basketball|Baseball|American football|Tennis|Golf|Hockey|Volleyball|Boxing|Wrestling|Swimming|Skiing|Snowboarding|Surfing|Skateboarding|Cycling|Gymnastics|Track and field|Rugby|Cricket|Bowling|Table tennis|Badminton|Pickleball|Lacrosse|Softball|Archery|Diving|Rowing|Fencing|Karate|Judo|Figure skating|Curling|Bobsledding|Water polo|Marathon|Rock climbing|Weightlifting|Triathlon|Sailing|Polo|Formula One|Darts|Billiards|Disc golf|Handball|High jump|Pole vault|Sprinting'),
 ('Countries','Mexico|Canada|United States|Brazil|Argentina|Chile|Colombia|Peru|Costa Rica|Cuba|Jamaica|Panama|Dominican Republic|Ecuador|Guatemala|Spain|Portugal|France|Italy|Germany|Greece|Sweden|Norway|Finland|Ireland|United Kingdom|Iceland|Switzerland|Poland|Netherlands|Belgium|Australia|New Zealand|Fiji|Japan|China|South Korea|India|Philippines|Vietnam|Thailand|Indonesia|Singapore|Turkey|Egypt|Morocco|Kenya|South Africa|Nigeria|Madagascar'),
 ('Movies','Titanic|Jaws|Jurassic Park|Toy Story|The Lion King|Shrek|Finding Nemo|The Incredibles|Frozen|Coco|Up|Ratatouille|Cars|Monsters Inc.|Kung Fu Panda|Ice Age|The Matrix|Inception|Interstellar|Avatar|The Avengers|Black Panther|Iron Man|The Dark Knight|Spider-Man|Star Wars|The Wizard of Oz|Back to the Future|Ghostbusters|Home Alone|Mean Girls|Clueless|Legally Blonde|The Notebook|Rocky|Creed|The Karate Kid|Top Gun|Gladiator|The Hunger Games|Twilight|The Lord of the Rings|Harry Potter|The Godfather|Forrest Gump|Barbie|Oppenheimer|La La Land|Get Out|The Truman Show'),
 ('Video Games','Minecraft|Fortnite|Roblox|Call of Duty|Rocket League|Grand Theft Auto|Super Mario Bros.|Mario Kart|Super Smash Bros.|The Legend of Zelda|Pokémon|Animal Crossing|Wii Sports|Tetris|Pac-Man|Space Invaders|Sonic the Hedgehog|Street Fighter|Mortal Kombat|Guitar Hero|Just Dance|The Sims|Stardew Valley|Among Us|Fall Guys|Candy Crush|Angry Birds|Clash of Clans|Subway Surfers|Temple Run|Halo|Destiny|Overwatch|Apex Legends|Valorant|League of Legends|World of Warcraft|Counter-Strike|Skyrim|Elden Ring|Red Dead Redemption|The Last of Us|God of War|Portal|Resident Evil|Doom|NBA 2K|Madden NFL|FIFA|Forza Horizon'),
 ('Household Items','Pillow|Blanket|Mattress|Couch|Armchair|Coffee table|Curtains|Blinds|Rug|Lamp|Mirror|Bookshelf|Dresser|Closet|Hanger|Laundry basket|Iron|Vacuum|Broom|Mop|Bucket|Trash can|Dishwasher|Refrigerator|Oven|Microwave|Toaster|Blender|Kettle|Coffee maker|Frying pan|Spatula|Whisk|Cutting board|Bowl|Plate|Fork|Spoon|Mug|Towel|Soap|Shampoo|Toothbrush|Toilet paper|Hair dryer|Shower curtain|Fan|Thermostat|Doorbell|Doormat'),
 ('Occupations','Teacher|Doctor|Nurse|Dentist|Veterinarian|Firefighter|Police officer|Chef|Baker|Barista|Waiter|Pilot|Flight attendant|Bus driver|Mechanic|Plumber|Electrician|Carpenter|Architect|Engineer|Software developer|Scientist|Astronaut|Farmer|Gardener|Artist|Photographer|Actor|Singer|Dancer|Author|Journalist|Lawyer|Judge|Accountant|Banker|Cashier|Librarian|Mail carrier|Hairdresser|Barber|Lifeguard|Coach|Referee|Detective|Magician|Zookeeper|Real estate agent|Construction worker|Graphic designer'),
 ('Celebrities','Taylor Swift|Beyoncé|Rihanna|Bad Bunny|Drake|Bruno Mars|Lady Gaga|Ariana Grande|Justin Bieber|Shakira|The Weeknd|Billie Eilish|Adele|Eminem|Snoop Dogg|Selena Gomez|Miley Cyrus|Ed Sheeran|Harry Styles|Dua Lipa|LeBron James|Michael Jordan|Stephen Curry|Kobe Bryant|Lionel Messi|Cristiano Ronaldo|Serena Williams|Simone Biles|Usain Bolt|Tom Brady|Dwayne Johnson|Kevin Hart|Zendaya|Tom Holland|Keanu Reeves|Leonardo DiCaprio|Tom Hanks|Will Smith|Jackie Chan|Jennifer Lopez|Margot Robbie|Pedro Pascal|Ryan Reynolds|Morgan Freeman|Adam Sandler|Oprah Winfrey|Gordon Ramsay|MrBeast|Sabrina Carpenter|Kendrick Lamar'),
 ('Brands','Nike|Adidas|Puma|Converse|Vans|New Balance|Gucci|Louis Vuitton|Zara|Patagonia|Apple|Samsung|Google|Microsoft|Amazon|Netflix|Spotify|YouTube|Instagram|TikTok|Disney|Nintendo|PlayStation|Xbox|Lego|IKEA|Walmart|Target|Costco|Starbucks|McDonald''s|Burger King|Taco Bell|Chipotle|Subway|Domino''s|Coca-Cola|Pepsi|Red Bull|Gatorade|Oreo|Doritos|Toyota|Honda|Ford|Tesla|BMW|Mercedes-Benz|Ferrari|Uber'),
 ('Transportation','Car|Pickup truck|Minivan|Convertible|Limousine|Taxi|School bus|Double-decker bus|Ambulance|Fire truck|Garbage truck|Tow truck|Delivery van|Semi-truck|Tractor|Bulldozer|Forklift|Motorcycle|Scooter|Bicycle|Tricycle|Skateboard|Roller skates|Golf cart|Go-kart|Snowmobile|Sled|Horse carriage|Wheelchair|Train|Subway train|Bullet train|Streetcar|Monorail|Cable car|Airplane|Helicopter|Hot air balloon|Rocket|Hang glider|Parachute|Cruise ship|Ferry|Sailboat|Speedboat|Submarine|Canoe|Kayak|Jet ski|Raft'),
 ('Clothing','T-shirt|Jeans|Shorts|Hoodie|Sweater|Jacket|Raincoat|Suit|Tie|Bow tie|Dress|Skirt|Blouse|Tank top|Sweatpants|Leggings|Pajamas|Bathrobe|Swimsuit|Bikini|Overalls|Uniform|Jersey|Tuxedo|Vest|Cardigan|Scarf|Gloves|Mittens|Beanie|Baseball cap|Cowboy hat|Sun hat|Socks|Sneakers|Boots|Sandals|Flip-flops|High heels|Slippers|Belt|Sunglasses|Watch|Earrings|Necklace|Bracelet|Ring|Purse|Apron|Poncho'),
 ('Technology','Smartphone|Laptop|Tablet|Smartwatch|Desktop computer|Monitor|Keyboard|Mouse|Printer|Scanner|Webcam|Microphone|Headphones|Earbuds|Speaker|Remote control|Television|Projector|Camera|Drone|Robot|Game controller|Virtual reality|Charger|Battery|USB drive|Hard drive|Router|Wi-Fi|Bluetooth|GPS|Satellite|Touchscreen|Password|QR code|Email|Text message|Video call|Selfie|Emoji|Hashtag|Podcast|Website|Search engine|Cloud storage|Artificial intelligence|Calculator|App|Alarm clock|3D printer'),
 ('Music','Guitar|Piano|Drums|Violin|Flute|Trumpet|Saxophone|Clarinet|Cello|Harp|Ukulele|Banjo|Harmonica|Accordion|Tambourine|Triangle|Maracas|Xylophone|Trombone|Bass guitar|Concert|Festival|Karaoke|Orchestra|Choir|Band|DJ|Solo|Duet|Chorus|Lyrics|Melody|Beat|Rhythm|Music video|Album|Playlist|Vinyl record|Cassette|Radio|Jazz|Rock|Pop|Hip-hop|Country music|Reggae|Salsa|Classical music|Heavy metal|Disco'),
 ('Places','Beach|Park|Zoo|Aquarium|Museum|Library|School|Hospital|Airport|Train station|Bus stop|Hotel|Restaurant|Coffee shop|Bakery|Grocery store|Mall|Movie theater|Stadium|Gym|Swimming pool|Playground|Amusement park|Water park|Carnival|Campground|Ski resort|Farm|Castle|Palace|Lighthouse|Bridge|Tunnel|Parking garage|Gas station|Car wash|Post office|Bank|Courtroom|Church|Salon|Barbershop|Bowling alley|Arcade|Casino|Bookstore|Pharmacy|Office|Fire station|Observatory'),
 ('Drinks','Water|Sparkling water|Coconut water|Milk|Chocolate milk|Strawberry milk|Almond milk|Oat milk|Soy milk|Milkshake|Smoothie|Lemonade|Pink lemonade|Limeade|Orange juice|Apple juice|Grape juice|Cranberry juice|Pineapple juice|Mango juice|Tomato juice|Carrot juice|Fruit punch|Iced tea|Sweet tea|Green tea|Black tea|Chai|Matcha|Bubble tea|Herbal tea|Coffee|Espresso|Latte|Cappuccino|Mocha|Cold brew|Iced coffee|Hot chocolate|Cola|Root beer|Ginger ale|Cream soda|Orange soda|Sports drink|Energy drink|Slushie|Horchata|Eggnog|Protein shake'),
 ('Nature','Mountain|River|Lake|Ocean|Waterfall|Canyon|Valley|Forest|Jungle|Desert|Island|Volcano|Glacier|Cave|Cliff|Hill|Pond|Swamp|Coral reef|Sand dune|Rainbow|Thunder|Lightning|Rain|Snow|Hail|Fog|Wind|Tornado|Hurricane|Earthquake|Sunrise|Sunset|Moon|Sun|Star|Cloud|Tree|Leaf|Flower|Cactus|Mushroom|Grass|Bamboo|Pine cone|Acorn|Moss|Sand|Pebble|Lava'),
 ('School','Pencil|Pen|Eraser|Ruler|Notebook|Binder|Backpack|Marker|Highlighter|Crayon|Colored pencil|Scissors|Glue stick|Stapler|Paper clip|Chalkboard|Whiteboard|Desk|Locker|Textbook|Worksheet|Homework|Quiz|Exam|Report card|Diploma|Graduation|Recess|Lunchbox|Cafeteria|Field trip|Principal|Classroom|Play|Detention|Yearbook|Bell|School dance|Science fair|Spelling bee|Math|History|Geography|Biology|Chemistry|English|Art class|Gym class|Study hall|Group project'),
 ('Hobbies','Reading|Painting|Drawing|Knitting|Crocheting|Sewing|Pottery|Woodworking|Photography|Gardening|Cooking|Baking|Hiking|Camping|Fishing|Birdwatching|Stargazing|Dancing|Singing|Acting|Writing|Journaling|Scrapbooking|Origami|Meditation|Yoga|Running|Walking|Traveling|Collecting stamps|Chess|Checkers|Crossword puzzles|Sudoku|Board games|Card tricks|Juggling|Volunteering|Blogging|Coding|Learning languages|Kite flying|Geocaching|Snorkeling|Scuba diving|Horseback riding|Rollerblading|Calligraphy|Flower arranging|Model building'),
 ('Everyday Objects','Keys|Wallet|Coin|Credit card|Receipt|Ticket|Passport|ID card|Umbrella|Water bottle|Shopping bag|Suitcase|Newspaper|Magazine|Envelope|Stamp|Postcard|Calendar|Compass|Map|Flashlight|Candle|Matchbox|Rubber band|Tape|String|Rope|Magnet|Button|Zipper|Shoelace|Comb|Hairbrush|Lip balm|Sunscreen|Bandage|Tissue|Hand sanitizer|Toothpaste|Dental floss|Perfume|Deodorant|Glasses|Keychain|Bottle cap|Straw|Napkin|Coaster|Padlock|Luggage tag'),
 ('Body Parts','Head|Hair|Forehead|Eyebrow|Eyelash|Eye|Ear|Nose|Cheek|Mouth|Lip|Tooth|Tongue|Chin|Jaw|Neck|Shoulder|Arm|Elbow|Wrist|Hand|Palm|Thumb|Finger|Fingernail|Knuckle|Chest|Back|Spine|Rib|Stomach|Belly button|Hip|Leg|Thigh|Knee|Ankle|Heel|Foot|Toe|Skin|Brain|Heart|Lung|Liver|Kidney|Bone|Muscle|Calf|Shin')
) as seed(pack,items) on conflict do nothing;
notify pgrst,'reload schema';
commit;
