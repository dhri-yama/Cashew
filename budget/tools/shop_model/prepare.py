"""Groups place types into labels and splits the names, so that no name in the
test set shares its first two words with a name used for training."""
import pyarrow.parquet as pq, pyarrow.compute as pc, re, random, collections, pickle, zlib
random.seed(1)
C={
'tea':'coffee_shop tea_room',
'dining':'restaurant casual_eatery fast_food_restaurant cafe bakery dessert_shop ice_cream_shop pizza_restaurant diner cafeteria food_truck_stand smoothie_juice_bar bar lounge caterer food_delivery_service burger_restaurant candy_store bar_and_grill_restaurant breakfast_and_brunch_restaurant food_court',
'groceries':'grocery_store indian_grocery_store convenience_store produce_store organic_grocery_store supermarket butcher_shop fishmonger specialty_foods_store dairy_store dairy_farm food_and_beverage_store meat_shop seafood_market',
'shopping':'clothing_store womens_clothing_store mens_clothing_store childrens_clothing_store mobile_phone_store electronics_store jewelry_store shoe_store furniture_store hardware_store fashion_accessories_store fashion_boutique bookstore eyewear_store appliance_store home_goods_store toy_store sporting_goods_store flowers_and_gifts_store computer_store department_store fabric_store lighting_store paint_store luggage_store bridal_shop sportswear_store arts_crafts_and_hobby_store mattress_store carpet_store home_improvement_store fashion_and_apparel_store shopping_mall bike_store pet_store',
'transit':'gas_station fueling_station taxi_service car_rental_service parking automotive_repair tire_dealer_and_repair tire_shop motorcycle_repair car_wash auto_parts_store bus_station train_station taxi_or_ride_share_service ev_charging_station',
'travel':'hotel resort lodging travel_service tour_operator travel_company travel_agent lodge bed_and_breakfast holiday_rental_home airport hostel',
'entertainment':'movie_theater amusement_park arcade bowling_alley theatre_venue water_park gaming_venue video_game_store',
'health':'pharmacy hospital doctors_office dental_clinic general_dentistry health_care diagnostic_imaging laboratory_testing physical_therapy outpatient_care_facility dermatology obstetrics_and_gynecology pediatric_clinic optometry orthopedics medical_supply_store vision_or_eye_care_clinic gym fitness_trainer yoga_studio veterinarian',
'beauty':'beauty_salon hair_salon spa barber makeup_artist nail_salon beauty_supply_store skin_care_and_makeup massage_therapy',
}
# Less typical places of a type, which would otherwise count as "other"
MORE={
'bills':'natural_gas_utility_provider telecommunications_service telecommunications_company internet_service_provider electric_utility_provider water_utility_provider utility_provider public_utility_provider cable_tv_service energy_company mobile_phone_service_provider',
'transit':'auto_detailing automotive_service auto_company battery_store motorcycle_dealer auto_dealer motorsport_vehicle_dealer towing_service truck_dealer used_auto_dealer auto_body_shop',
'travel':'guest_house campground motel inn cottage bus_service airline private_lodging passport_and_visa_service',
'shopping':'building_supply_store nursery_and_gardening_store textile_manufacturer jewelry_and_watches_manufacturer computer_hardware_company mobile_phone_repair electronic_equipment_supplier tailor clothing_alteration_service',
'beauty':'tattoo_and_piercing aesthetician cosmetic_product_manufacturer',
'entertainment':'dance_club zoo museum aquarium nightclub',
'health':'surgery medical_service_organization medical_service naturopathic_medicine blood_and_plasma_donation_center dental_service eye_care_clinic fitness_studio counseling',
}
M={t:k for d in (C,MORE) for k,v in d.items() for t in v.split()}
skip={'shopping','food_and_drink','professional_service','historic_site','event_or_party_service','arts_and_entertainment','manufacturer',None,'party_and_event_planning','stadium_arena','sport_or_fitness_facility','medical_service','naturopathic_medicine','pharmaceutical_company','warehouse_club_store','travel_and_transportation','automotive_service','auto_dealer','motorcycle_dealer','food_beverage_distributor','farm','agriculture'}
T=pq.read_table('in.parquet').to_pydict()
def norm(s): return re.sub('[^a-z]+',' ',re.sub("['’`]",'',s.lower())).strip()
skip-=set(M)
rows={}
for n,c,t in zip(T['name'],T['conf'],T['tax']):
    if not n or c<0.5 or t in skip: continue
    if sum(ch.isalpha() and ord(ch)>591 for ch in n)>2: continue
    k=M.get(t) or ('shopping' if t.endswith('_store') else None) or ('dining' if t.endswith('restaurant') else 'other')
    n=re.split(r'\s[-–|]\s|[|(,:•]|\s-|-\s',n)[0]
    n=norm(n)
    if len(n)<4 or len(n)>60: continue
    rows.setdefault(n,collections.Counter())[k]+=1
out=[]
for n,c in rows.items():
    k,v=c.most_common(1)[0]
    if v/sum(c.values())>=.7: out.append((n,k))
from faker import Faker
import faker.providers.person as pp
f=Faker('en_IN'); Faker.seed(1)
from faker.providers.person.en_IN import Provider as P
first=[norm(x) for x in dict.fromkeys(list(P.first_names))]; last=[norm(x) for x in dict.fromkeys(P.last_names)]
print('names',len(first),len(last))
random.shuffle(first); random.shuffle(last)
def grp(n): return ' '.join(n.split()[:2])
def split(n): return zlib.crc32(grp(n).encode())%20
tr=[r for r in out if split(r[0])>=3]; te=[r for r in out if split(r[0])<2]; dv=[r for r in out if split(r[0])==2]
def people(F,L,n):
    r=[]
    for _ in range(n):
        a,b,c=random.choice(F),random.choice(L),random.choice(F)
        r.append((random.choice([f'{a} {b}',f'{a} {b}',f'mr {a} {b}',f'mrs {a} {b}',f'{a} {c} {b}',f'{a} {b[0]}',f'{b} {a}',f'{a}',f'{a}{b}', f'{a} kumar {b}']),'other'))
    return r
a,b=int(len(first)*.8),int(len(last)*.8)
print(len(out),collections.Counter(k for _,k in out))
pickle.dump(dict(train=tr,dev=dv,test=te,ptrain=people(first[:a],last[:b],60000),ptest=people(first[a:],last[b:],3000)),open('d.pkl','wb'))
