# Flight Booking App

A web app for searching and booking flights, built with Python, Flask, and PostgreSQL for CS 425 (Database Organization).

## Features

- Search one-way or round-trip flights with up to two stops, and filter by price and travel time
- Book or cancel economy and first-class seats
- Find connecting routes with a recursive SQL query
- Prevent overbooking with database triggers and row locking

## Running it

You’ll need Python 3 and PostgreSQL.

```
createdb airline
psql -d airline -f sql/schema.sql
psql -d airline -f sql/sample_data.sql
pip install -r requirements.txt
python app.py
```

Open http://127.0.0.1:5000 and log in as `jdoe@hawk.iit.edu`. The sample flights run from December 2026 through February 2027.

If PostgreSQL needs a username and password, set the `DATABASE_URL` environment variable first:
`dbname=airline user=postgres password=yourpassword host=localhost`

This is a class project, and all data and personal information are made up
