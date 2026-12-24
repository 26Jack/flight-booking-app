-- sample data, run this after schema.sql
-- flights run every day from 2026-12-01 to 2027-02-28, all times are in one time zone to keep it simple

INSERT INTO airport (iata_code, name, country, state) VALUES
('ORD', 'O''Hare International Airport', 'USA', 'Illinois'),
('MDW', 'Chicago Midway International Airport', 'USA', 'Illinois'),
('LAX', 'Los Angeles International Airport', 'USA', 'California'),
('SFO', 'San Francisco International Airport', 'USA', 'California'),
('JFK', 'John F. Kennedy International Airport', 'USA', 'New York'),
('ATL', 'Hartsfield-Jackson Atlanta International Airport', 'USA', 'Georgia'),
('DFW', 'Dallas/Fort Worth International Airport', 'USA', 'Texas'),
('DEN', 'Denver International Airport', 'USA', 'Colorado'),
('SEA', 'Seattle-Tacoma International Airport', 'USA', 'Washington'),
('YYZ', 'Toronto Pearson International Airport', 'Canada', 'Ontario'),
('LHR', 'Heathrow Airport', 'United Kingdom', NULL),
('CDG', 'Charles de Gaulle Airport', 'France', NULL);

INSERT INTO airline (code, name, country) VALUES
('AA', 'American Airlines', 'USA'),
('UA', 'United Airlines', 'USA'),
('DL', 'Delta Air Lines', 'USA'),
('AS', 'Alaska Airlines', 'USA'),
('WN', 'Southwest Airlines', 'USA'),
('AC', 'Air Canada', 'Canada'),
('BA', 'British Airways', 'United Kingdom'),
('AF', 'Air France', 'France');

CREATE TEMP TABLE route (al CHAR(2), num INT, dep CHAR(3), arr CHAR(3), dep_t TIME, mins INT,
                         first_cap INT, econ_cap INT, econ NUMERIC, first NUMERIC);
INSERT INTO route VALUES
('AA', 100, 'ORD', 'LAX', '08:00', 270, 12, 120, 249, 899),
('AA', 101, 'LAX', 'ORD', '09:00', 250, 12, 120, 239, 879),
('AA', 200, 'ORD', 'DFW', '07:00', 150, 8, 90, 139, 499),
('AA', 201, 'DFW', 'LAX', '11:00', 195, 8, 90, 159, 549),
('AA', 202, 'LAX', 'DFW', '08:00', 180, 8, 90, 155, 539),
('AA', 203, 'DFW', 'ORD', '13:00', 150, 8, 90, 135, 489),
('AA', 600, 'JFK', 'LHR', '18:00', 420, 16, 180, 549, 3899),
('UA', 300, 'ORD', 'DEN', '07:30', 150, 10, 100, 129, 459),
('UA', 301, 'DEN', 'LAX', '11:30', 150, 10, 100, 119, 429),
('UA', 302, 'LAX', 'DEN', '07:00', 140, 10, 100, 115, 419),
('UA', 303, 'DEN', 'ORD', '11:00', 150, 10, 100, 125, 449),
('UA', 400, 'ORD', 'SFO', '10:00', 280, 12, 120, 269, 949),
('UA', 401, 'SFO', 'ORD', '08:00', 260, 12, 120, 259, 929),
('UA', 410, 'SFO', 'SEA', '16:00', 130, 6, 70, 99, 349),
('UA', 411, 'SEA', 'SFO', '09:00', 125, 6, 70, 95, 339),
('DL', 500, 'ORD', 'ATL', '06:30', 120, 10, 110, 119, 429),
('DL', 501, 'ATL', 'JFK', '10:00', 135, 10, 110, 139, 479),
('DL', 502, 'JFK', 'ATL', '09:00', 150, 10, 110, 135, 469),
('DL', 503, 'ATL', 'ORD', '14:00', 130, 10, 110, 115, 419),
('DL', 504, 'ORD', 'JFK', '12:00', 140, 10, 110, 179, 619),
('DL', 505, 'JFK', 'ORD', '16:00', 165, 10, 110, 175, 609),
('AS', 20,  'SEA', 'ORD', '07:00', 240, 8, 90, 199, 699),
('AS', 21,  'ORD', 'SEA', '15:00', 270, 8, 90, 209, 719),
('WN', 1500, 'MDW', 'DEN', '08:15', 155, 1, 2, 89, 199),
('WN', 1501, 'DEN', 'MDW', '14:30', 145, 1, 2, 85, 189),
('AC', 760, 'YYZ', 'ORD', '09:00', 110, 8, 80, 149, 529),
('AC', 761, 'ORD', 'YYZ', '13:00', 105, 8, 80, 145, 519),
('BA', 178, 'LHR', 'JFK', '11:00', 480, 14, 160, 529, 3699),
('BA', 296, 'ORD', 'LHR', '20:00', 480, 14, 160, 589, 4199),
('BA', 297, 'LHR', 'ORD', '12:00', 540, 14, 160, 579, 4099),
('AF', 22,  'JFK', 'CDG', '19:00', 435, 12, 150, 569, 3999),
('AF', 23,  'CDG', 'JFK', '10:30', 500, 12, 150, 559, 3899);

INSERT INTO flight
SELECT r.al, r.num, d::date, r.dep, r.arr,
       d + r.dep_t, d + r.dep_t + r.mins * interval '1 minute',
       r.first_cap, r.econ_cap
  FROM route r, generate_series(date '2026-12-01', date '2027-02-28', interval '1 day') d;

-- prices change a bit depending on day of the week
INSERT INTO price
SELECT r.al, r.num, d::date, c.cls::seat_class,
       CASE c.cls WHEN 'Economy' THEN r.econ + 15 * extract(dow FROM d)
                  ELSE r.first + 40 * extract(dow FROM d) END
  FROM route r,
       generate_series(date '2026-12-01', date '2027-02-28', interval '1 day') d,
       (VALUES ('Economy'), ('First')) c(cls);

DROP TABLE route;

INSERT INTO customer (email, name, home_airport) VALUES
('jdoe@hawk.iit.edu', 'Jane Doe', 'ORD'),
('asmith@example.com', 'Alex Smith', 'LAX'),
('newuser@example.com', 'Sam Lee', NULL);

INSERT INTO address (email, street, city, state, zip, country) VALUES
('jdoe@hawk.iit.edu', '10 W 35th St', 'Chicago', 'Illinois', '60616', 'USA'),
('jdoe@hawk.iit.edu', '742 Evergreen Ter', 'Springfield', 'Illinois', '62704', 'USA'),
('asmith@example.com', '1 World Way', 'Los Angeles', 'California', '90045', 'USA');

INSERT INTO credit_card (card_number, email, holder_name, exp_date, billing_address_id)
SELECT '4111111111111111', 'jdoe@hawk.iit.edu', 'Jane Doe', '2029-08-31', min(address_id)
  FROM address WHERE email = 'jdoe@hawk.iit.edu';
INSERT INTO credit_card (card_number, email, holder_name, exp_date, billing_address_id)
SELECT '5555555555554444', 'jdoe@hawk.iit.edu', 'Jane Doe', '2028-03-31', max(address_id)
  FROM address WHERE email = 'jdoe@hawk.iit.edu';
INSERT INTO credit_card (card_number, email, holder_name, exp_date, billing_address_id)
SELECT '378282246310005', 'asmith@example.com', 'Alex Smith', '2030-01-31', address_id
  FROM address WHERE email = 'asmith@example.com';

-- jane: round trip ORD-LAX through DEN, direct on the way back
-- alex and jane take both economy seats on WN 1500 (12/18) so only first is left
WITH b AS (
    INSERT INTO booking (email, card_number) VALUES ('jdoe@hawk.iit.edu', '4111111111111111')
    RETURNING booking_id
)
INSERT INTO booking_flight
SELECT booking_id, al, num, d, cls::seat_class FROM b, (VALUES
    ('UA', 300, date '2026-12-20', 'Economy'),
    ('UA', 301, date '2026-12-20', 'Economy'),
    ('AA', 101, date '2026-12-27', 'First')) f(al, num, d, cls);

WITH b AS (
    INSERT INTO booking (email, card_number) VALUES ('asmith@example.com', '378282246310005')
    RETURNING booking_id
)
INSERT INTO booking_flight
SELECT booking_id, 'WN', 1500, date '2026-12-18', 'Economy' FROM b;

WITH b AS (
    INSERT INTO booking (email, card_number) VALUES ('jdoe@hawk.iit.edu', '5555555555554444')
    RETURNING booking_id
)
INSERT INTO booking_flight
SELECT booking_id, 'WN', 1500, date '2026-12-18', 'Economy' FROM b;
