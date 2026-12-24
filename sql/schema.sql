-- cs 425 project phase 2 - airline booking schema (postgres)
--
-- notes on going from the ER diagram to tables:
--  * address, flight and price are weak entities so their keys include the owner's key
--  * booking_flight (the includes relationship) points at price (flight + seat_class) instead of just flight,
--    that way you can't book a class that doesn't have a price. flight key is still in there
--  * home airport, billed to, owns, makes, paid with, departs from, arrives at and operates are all
--    many-to-one so they're just FKs on the many side
--  * duration and seats left are derived so we don't store them, see the flight_info view

DROP VIEW IF EXISTS flight_info;
DROP TABLE IF EXISTS booking_flight, booking, price, flight, credit_card, address, customer, airline, airport CASCADE;
DROP TYPE IF EXISTS seat_class;

CREATE TYPE seat_class AS ENUM ('Economy', 'First');

CREATE TABLE airport (
    iata_code   CHAR(3)      PRIMARY KEY CHECK (iata_code ~ '^[A-Z]{3}$'),
    name        VARCHAR(100) NOT NULL,
    country     VARCHAR(60)  NOT NULL,
    state       VARCHAR(60),
    CHECK (state IS NULL OR country IN ('USA', 'Canada'))
);

CREATE TABLE airline (
    code        CHAR(2)      PRIMARY KEY CHECK (code ~ '^[A-Z0-9]{2}$'),
    name        VARCHAR(100) NOT NULL,
    country     VARCHAR(60)  NOT NULL
);

CREATE TABLE customer (
    email         VARCHAR(254) PRIMARY KEY CHECK (email LIKE '%_@_%'),
    name          VARCHAR(100) NOT NULL,
    home_airport  CHAR(3) REFERENCES airport ON UPDATE CASCADE ON DELETE SET NULL
);

CREATE TABLE address (
    email       VARCHAR(254) REFERENCES customer ON UPDATE CASCADE ON DELETE CASCADE,
    address_id  INT GENERATED ALWAYS AS IDENTITY,
    street      VARCHAR(120) NOT NULL,
    city        VARCHAR(60)  NOT NULL,
    state       VARCHAR(60),
    zip         VARCHAR(12)  NOT NULL,
    country     VARCHAR(60)  NOT NULL,
    PRIMARY KEY (email, address_id)
);

-- billing address FK includes email so it has to be one of the card owner's addresses
-- NO ACTION means you can't delete an address while a card still bills to it
CREATE TABLE credit_card (
    card_number         VARCHAR(19)  PRIMARY KEY CHECK (card_number ~ '^[0-9]{12,19}$'),
    email               VARCHAR(254) NOT NULL REFERENCES customer ON UPDATE CASCADE ON DELETE CASCADE,
    holder_name         VARCHAR(100) NOT NULL,
    exp_date            DATE         NOT NULL,
    billing_address_id  INT          NOT NULL,
    UNIQUE (card_number, email),
    FOREIGN KEY (email, billing_address_id) REFERENCES address (email, address_id)
        ON UPDATE CASCADE ON DELETE NO ACTION
);

CREATE TABLE flight (
    airline_code      CHAR(2)   REFERENCES airline ON UPDATE CASCADE,
    flight_number     INT       CHECK (flight_number BETWEEN 1 AND 9999),
    flight_date       DATE,
    dep_airport       CHAR(3)   NOT NULL REFERENCES airport ON UPDATE CASCADE,
    arr_airport       CHAR(3)   NOT NULL REFERENCES airport ON UPDATE CASCADE,
    departure_time    TIMESTAMP NOT NULL,
    arrival_time      TIMESTAMP NOT NULL,
    first_capacity    INT       NOT NULL CHECK (first_capacity >= 0),
    economy_capacity  INT       NOT NULL CHECK (economy_capacity >= 0),
    PRIMARY KEY (airline_code, flight_number, flight_date),
    CHECK (dep_airport <> arr_airport),
    CHECK (arrival_time > departure_time),
    CHECK (departure_time::date = flight_date)
);

CREATE TABLE price (
    airline_code   CHAR(2),
    flight_number  INT,
    flight_date    DATE,
    seat_class     seat_class,
    amount         NUMERIC(10,2) NOT NULL CHECK (amount > 0),
    PRIMARY KEY (airline_code, flight_number, flight_date, seat_class),
    FOREIGN KEY (airline_code, flight_number, flight_date) REFERENCES flight
        ON UPDATE CASCADE ON DELETE CASCADE
);

-- card FK includes email so you can only book with your own card
-- also means a card can't be deleted until its bookings are cancelled
CREATE TABLE booking (
    booking_id    INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    email         VARCHAR(254) NOT NULL REFERENCES customer ON UPDATE CASCADE ON DELETE CASCADE,
    card_number   VARCHAR(19)  NOT NULL,
    booking_date  TIMESTAMP    NOT NULL DEFAULT now(),
    FOREIGN KEY (card_number, email) REFERENCES credit_card (card_number, email) ON UPDATE CASCADE
);

-- cancelling a booking just deletes it, this cascades and frees the seats
CREATE TABLE booking_flight (
    booking_id     INT REFERENCES booking ON DELETE CASCADE,
    airline_code   CHAR(2),
    flight_number  INT,
    flight_date    DATE,
    seat_class     seat_class NOT NULL,
    PRIMARY KEY (booking_id, airline_code, flight_number, flight_date),
    FOREIGN KEY (airline_code, flight_number, flight_date, seat_class) REFERENCES price
        ON UPDATE CASCADE
);

-- first class has to cost more than economy on the same flight
-- deferred so you can change both prices in one transaction
CREATE OR REPLACE FUNCTION check_price_order() RETURNS trigger AS $$
DECLARE e NUMERIC; f NUMERIC;
BEGIN
    SELECT max(amount) FILTER (WHERE seat_class = 'Economy'),
           max(amount) FILTER (WHERE seat_class = 'First')
      INTO e, f
      FROM price
     WHERE (airline_code, flight_number, flight_date) = (NEW.airline_code, NEW.flight_number, NEW.flight_date);
    IF e IS NOT NULL AND f IS NOT NULL AND f <= e THEN
        RAISE EXCEPTION 'First class price (%) must be higher than Economy (%) for flight % % %',
            f, e, NEW.airline_code, NEW.flight_number, NEW.flight_date;
    END IF;
    RETURN NULL;
END $$ LANGUAGE plpgsql;

CREATE CONSTRAINT TRIGGER price_order
    AFTER INSERT OR UPDATE ON price
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION check_price_order();

-- can't book more seats than the capacity for that class. locking the flight row
-- stops two people from grabbing the last seat at the same time
CREATE OR REPLACE FUNCTION check_capacity() RETURNS trigger AS $$
DECLARE cap INT; booked INT;
BEGIN
    SELECT CASE WHEN NEW.seat_class = 'First' THEN first_capacity ELSE economy_capacity END
      INTO cap
      FROM flight
     WHERE (airline_code, flight_number, flight_date) = (NEW.airline_code, NEW.flight_number, NEW.flight_date)
       FOR UPDATE;

    SELECT count(*) INTO booked
      FROM booking_flight
     WHERE (airline_code, flight_number, flight_date, seat_class)
         = (NEW.airline_code, NEW.flight_number, NEW.flight_date, NEW.seat_class)
       AND booking_id <> NEW.booking_id;

    IF booked >= cap THEN
        RAISE EXCEPTION 'No % seats left on flight % % %',
            NEW.seat_class, NEW.airline_code, NEW.flight_number, NEW.flight_date;
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER capacity_check
    BEFORE INSERT OR UPDATE ON booking_flight
    FOR EACH ROW EXECUTE FUNCTION check_capacity();

-- can't lower capacity below what's already booked
CREATE OR REPLACE FUNCTION check_capacity_shrink() RETURNS trigger AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM booking_flight b
         WHERE (b.airline_code, b.flight_number, b.flight_date) = (NEW.airline_code, NEW.flight_number, NEW.flight_date)
         GROUP BY b.seat_class
        HAVING count(*) > CASE WHEN b.seat_class = 'First' THEN NEW.first_capacity ELSE NEW.economy_capacity END
    ) THEN
        RAISE EXCEPTION 'Capacity is below seats already booked on flight % % %',
            NEW.airline_code, NEW.flight_number, NEW.flight_date;
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER capacity_shrink_check
    BEFORE UPDATE OF first_capacity, economy_capacity ON flight
    FOR EACH ROW EXECUTE FUNCTION check_capacity_shrink();

-- indexes (PKs and UNIQUE already get one automatically)

-- flight search starts from departure airport + date, then chains on arrival airport
CREATE INDEX flight_dep_idx ON flight (dep_airport, flight_date, departure_time);
CREATE INDEX flight_arr_idx ON flight (arr_airport, flight_date);

-- for counting booked seats per flight/class, PK starts with booking_id so it doesn't help here
CREATE INDEX booking_flight_flight_idx ON booking_flight (airline_code, flight_number, flight_date, seat_class);

-- for "my bookings" / "my cards" and FK checks when deleting cards or customers
CREATE INDEX booking_email_idx ON booking (email);
CREATE INDEX booking_card_idx ON booking (card_number);
CREATE INDEX credit_card_email_idx ON credit_card (email);
CREATE INDEX credit_card_billing_idx ON credit_card (email, billing_address_id);
CREATE INDEX customer_home_airport_idx ON customer (home_airport);

-- stuff the flight search needs: duration, seats left and price per class
-- price shows up as null if that class is sold out
CREATE VIEW flight_info AS
SELECT f.*,
       f.arrival_time - f.departure_time AS duration,
       f.first_capacity   - coalesce(b.first_booked, 0)   AS first_left,
       f.economy_capacity - coalesce(b.economy_booked, 0) AS economy_left,
       CASE WHEN f.economy_capacity > coalesce(b.economy_booked, 0) THEN pe.amount END AS economy_price,
       CASE WHEN f.first_capacity   > coalesce(b.first_booked, 0)   THEN pf.amount END AS first_price
  FROM flight f
  LEFT JOIN (
        SELECT airline_code, flight_number, flight_date,
               count(*) FILTER (WHERE seat_class = 'First')   AS first_booked,
               count(*) FILTER (WHERE seat_class = 'Economy') AS economy_booked
          FROM booking_flight
         GROUP BY airline_code, flight_number, flight_date
       ) b USING (airline_code, flight_number, flight_date)
  LEFT JOIN price pe ON (pe.airline_code, pe.flight_number, pe.flight_date, pe.seat_class)
                      = (f.airline_code, f.flight_number, f.flight_date, 'Economy')
  LEFT JOIN price pf ON (pf.airline_code, pf.flight_number, pf.flight_date, pf.seat_class)
                      = (f.airline_code, f.flight_number, f.flight_date, 'First');
