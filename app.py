import os
import calendar
from datetime import date
from functools import wraps
from itertools import groupby

import psycopg2
import psycopg2.errors as pgerr
import psycopg2.extras
from flask import Flask, g, render_template, request, redirect, url_for, session, flash, abort

app = Flask(__name__)
app.secret_key = os.environ.get("SECRET_KEY", "dev")
DB = os.environ.get("DATABASE_URL", "dbname=airline")
MAX_LEGS = 3


def db():
    if "db" not in g:
        g.db = psycopg2.connect(DB, cursor_factory=psycopg2.extras.RealDictCursor)
    return g.db


@app.teardown_appcontext
def close_db(e):
    conn = g.pop("db", None)
    if conn:
        conn.close()


def q(sql, args=(), one=False):
    with db().cursor() as cur:
        cur.execute(sql, args)
        rows = cur.fetchall() if cur.description else None
    if one:
        return rows[0] if rows else None
    return rows


def write(sql, args=(), errors={}):
    try:
        q(sql, args)
        db().commit()
        return True
    except psycopg2.Error as e:
        db().rollback()
        flash(errors.get(type(e), e.diag.message_primary))
        return False


def login_required(f):
    @wraps(f)
    def wrapper(*a, **kw):
        if "email" not in session:
            return redirect(url_for("login", next=request.full_path))
        return f(*a, **kw)
    return wrapper


def airports():
    return q("select iata_code, name from airport order by iata_code")


@app.template_filter("money")
def money(v):
    return "" if v is None else f"${v:,.2f}"


@app.template_filter("dur")
def dur(td):
    m = int(td.total_seconds() // 60)
    return f"{m // 60}h {m % 60:02d}m"


@app.template_filter("dt")
def dt(v):
    return v.strftime("%b %d %H:%M")


# ---- accounts ----

@app.route("/")
def index():
    return render_template("index.html", airports=airports(), a={})


@app.route("/register", methods=["GET", "POST"])
def register():
    if request.method == "POST":
        f = request.form
        email = f["email"].strip().lower()
        if write("insert into customer (email, name, home_airport) values (%s, %s, %s)",
                 (email, f["name"].strip(), f["home_airport"] or None),
                 {pgerr.UniqueViolation: "there's already an account with that email",
                  pgerr.CheckViolation: "that email doesn't look right"}):
            session["email"] = email
            return redirect(url_for("account"))
    return render_template("register.html", airports=airports())


@app.route("/login", methods=["GET", "POST"])
def login():
    if request.method == "POST":
        email = request.form["email"].strip().lower()
        if q("select 1 from customer where email = %s", (email,), one=True):
            session["email"] = email
            return redirect(request.args.get("next") or url_for("index"))
        flash("no account with that email")
    return render_template("login.html")


@app.route("/logout")
def logout():
    session.clear()
    return redirect(url_for("index"))


@app.route("/account", methods=["GET", "POST"])
@login_required
def account():
    me = session["email"]
    if request.method == "POST":
        if write("update customer set name = %s, home_airport = %s where email = %s",
                 (request.form["name"].strip(), request.form["home_airport"] or None, me)):
            flash("saved")
        return redirect(url_for("account"))
    return render_template(
        "account.html",
        me=q("select * from customer where email = %s", (me,), one=True),
        addrs=q("select * from address where email = %s order by address_id", (me,)),
        cards=q("""select c.*, a.street, a.city from credit_card c
                   join address a on (a.email, a.address_id) = (c.email, c.billing_address_id)
                   where c.email = %s order by c.exp_date""", (me,)),
        airports=airports())


@app.route("/address/new", methods=["GET", "POST"], defaults={"aid": None})
@app.route("/address/<int:aid>", methods=["GET", "POST"])
@login_required
def address(aid):
    me = session["email"]
    if request.method == "POST":
        f = request.form
        vals = (f["street"], f["city"], f["state"] or None, f["zip"], f["country"], me)
        if aid is None:
            ok = write("insert into address (street, city, state, zip, country, email) values (%s, %s, %s, %s, %s, %s)", vals)
        else:
            ok = write("""update address set street = %s, city = %s, state = %s, zip = %s, country = %s
                          where email = %s and address_id = %s""", vals + (aid,))
        if ok:
            return redirect(url_for("account"))
        a = f
    elif aid is None:
        a = {}
    else:
        a = q("select * from address where email = %s and address_id = %s", (me, aid), one=True) or abort(404)
    return render_template("address.html", a=a, aid=aid)


@app.post("/address/<int:aid>/delete")
@login_required
def delete_address(aid):
    write("delete from address where email = %s and address_id = %s", (session["email"], aid),
          {pgerr.ForeignKeyViolation: "that's the billing address for a card, delete or change the card first"})
    return redirect(url_for("account"))


def month_end(s):
    y, m = map(int, s.split("-"))
    return date(y, m, calendar.monthrange(y, m)[1])


@app.route("/card/new", methods=["GET", "POST"], defaults={"num": None})
@app.route("/card/<num>", methods=["GET", "POST"])
@login_required
def card(num):
    me = session["email"]
    addrs = q("select * from address where email = %s order by address_id", (me,))
    if not addrs:
        flash("add an address first, every card needs a billing address")
        return redirect(url_for("account"))
    if request.method == "POST":
        f = request.form
        vals = (f["card_number"].replace(" ", ""), f["holder_name"], month_end(f["exp"]), int(f["billing"]))
        errs = {pgerr.UniqueViolation: "that card is already on file",
                pgerr.CheckViolation: "card number should be 12-19 digits",
                pgerr.ForeignKeyViolation: "can't change the number of a card that's used by a booking"}
        if num is None:
            ok = write("""insert into credit_card (card_number, holder_name, exp_date, billing_address_id, email)
                          values (%s, %s, %s, %s, %s)""", vals + (me,), errs)
        else:
            ok = write("""update credit_card set card_number = %s, holder_name = %s, exp_date = %s, billing_address_id = %s
                          where email = %s and card_number = %s""", vals + (me, num), errs)
        if ok:
            return redirect(url_for("account"))
        c = dict(f)
    elif num is None:
        c = {}
    else:
        c = q("select * from credit_card where email = %s and card_number = %s", (me, num), one=True) or abort(404)
        c["exp"] = c["exp_date"].strftime("%Y-%m")
        c["billing"] = c["billing_address_id"]
    return render_template("card.html", c=c, num=num, addrs=addrs)


@app.post("/card/<num>/delete")
@login_required
def delete_card(num):
    write("delete from credit_card where email = %s and card_number = %s", (session["email"], num),
          {pgerr.ForeignKeyViolation: "that card was used for a booking, cancel the booking first"})
    return redirect(url_for("account"))


# ---- search ----

SEARCH_SQL = """
with recursive f as materialized (
    select airline_code, flight_number, flight_date, dep_airport, arr_airport,
           departure_time, arrival_time, economy_price ep, first_price fp
    from flight_info
    where flight_date between %(date)s and %(date)s::date + 2
      and (economy_left > 0 or first_left > 0)
),
c as (
    select array[airline_code || '-' || flight_number || '-' || flight_date] legs,
           array[dep_airport::text, arr_airport::text] path,
           arr_airport cur, departure_time start, arrival_time finish, ep, fp, 1 n
    from f
    where dep_airport = %(src)s and flight_date = %(date)s
      and arrival_time - departure_time <= %(hours)s * interval '1 hour'
    union all
    select c.legs || (f.airline_code || '-' || f.flight_number || '-' || f.flight_date),
           c.path || f.arr_airport::text, f.arr_airport, c.start, f.arrival_time,
           c.ep + f.ep, c.fp + f.fp, c.n + 1
    from c join f on f.dep_airport = c.cur
    where c.cur <> %(dst)s and c.n < %(maxn)s
      and f.departure_time between c.finish + interval '45 minutes' and c.finish + interval '12 hours'
      and f.arrival_time - c.start <= %(hours)s * interval '1 hour'
      and f.arr_airport <> all(c.path)
),
r as (
    select legs, path, start, finish, finish - start duration, n,
           case when %(price)s is null or ep <= %(price)s then ep end ep,
           case when %(price)s is null or fp <= %(price)s then fp end fp
    from c
    where cur = %(dst)s
)
select * from r
where ep is not null or fp is not null
order by {order}, start
limit 50
"""


def find(src, dst, day, maxn, hours, price, sort):
    order = "duration" if sort == "duration" else "least(ep, fp)"
    return q(SEARCH_SQL.format(order=order),
             dict(src=src, dst=dst, date=day, maxn=maxn, hours=hours or 72, price=price or None))


@app.route("/search")
def search():
    a = request.args
    if not (a.get("src") and a.get("dst") and a.get("date")):
        flash("pick a from airport, to airport and date")
        return redirect(url_for("index"))
    if a["src"] == a["dst"]:
        flash("from and to can't be the same airport")
        return redirect(url_for("index"))
    round_trip = a.get("round_trip") == "1"
    if round_trip and not a.get("ret_date"):
        flash("pick a return date")
        return redirect(url_for("index"))
    opts = dict(maxn=max(1, min(int(a.get("max_legs") or MAX_LEGS), MAX_LEGS)),
                hours=a.get("max_hours"), price=a.get("max_price"), sort=a.get("sort"))
    out = find(a["src"], a["dst"], a["date"], **opts)
    ret = find(a["dst"], a["src"], a["ret_date"], **opts) if round_trip else None
    return render_template("search.html", out=out, ret=ret, airports=airports(), a=a)


def parse_legs(s):
    legs = []
    for k in s.split(","):
        p = k.split("-")
        legs.append((p[0], int(p[1]), "-".join(p[2:])))
    return legs


def leg_info(legs):
    rows = []
    for l in legs:
        r = q("""select fi.*, d.name dep_name, a.name arr_name from flight_info fi
                 join airport d on d.iata_code = fi.dep_airport
                 join airport a on a.iata_code = fi.arr_airport
                 where (airline_code, flight_number, flight_date) = (%s, %s, %s)""", l, one=True)
        rows.append(r or abort(404))
    return rows


@app.route("/connection")
def connection():
    try:
        flights = leg_info(parse_legs(request.args["legs"]))
    except (KeyError, ValueError, IndexError):
        abort(400)
    ep = None if any(f["economy_price"] is None for f in flights) else sum(f["economy_price"] for f in flights)
    fp = None if any(f["first_price"] is None for f in flights) else sum(f["first_price"] for f in flights)
    return render_template("connection.html", flights=flights, ep=ep, fp=fp,
                           duration=flights[-1]["arrival_time"] - flights[0]["departure_time"])


# ---- booking ----

def parse_choice(s):
    legs, cls = s.split("|")
    if cls not in ("Economy", "First"):
        raise ValueError
    return parse_legs(legs), cls


@app.route("/book", methods=["GET", "POST"])
@login_required
def book():
    me = session["email"]
    try:
        parts = [parse_choice(request.args[k]) for k in ("out", "ret") if request.args.get(k)]
    except (ValueError, IndexError):
        abort(400)
    if not parts:
        flash("pick a flight first")
        return redirect(request.referrer or url_for("index"))

    if request.method == "POST":
        try:
            with db().cursor() as cur:
                cur.execute("insert into booking (email, card_number) values (%s, %s) returning booking_id",
                            (me, request.form["card"]))
                bid = cur.fetchone()["booking_id"]
                for legs, cls in parts:
                    for l in legs:
                        cur.execute("insert into booking_flight values (%s, %s, %s, %s, %s)", (bid, *l, cls))
            db().commit()
            flash(f"booked! confirmation #{bid}")
            return redirect(url_for("bookings"))
        except psycopg2.Error as e:
            db().rollback()
            flash(e.diag.message_primary)
            return redirect(request.full_path)

    trips = []
    for legs, cls in parts:
        rows = []
        for l in legs:
            r = q("""select f.*, p.amount from flight f join price p using (airline_code, flight_number, flight_date)
                     where (airline_code, flight_number, flight_date, seat_class) = (%s, %s, %s, %s)""",
                  (*l, cls), one=True)
            rows.append(r or abort(404))
        trips.append(dict(cls=cls, flights=rows, total=sum(r["amount"] for r in rows)))
    cards = q("select * from credit_card where email = %s order by exp_date", (me,))
    return render_template("book.html", trips=trips, cards=cards, total=sum(t["total"] for t in trips))


@app.route("/bookings")
@login_required
def bookings():
    rows = q("""select b.booking_id, b.booking_date, b.card_number, bf.*, f.dep_airport, f.arr_airport,
                       f.departure_time, f.arrival_time, p.amount
                from booking b
                join booking_flight bf using (booking_id)
                join flight f using (airline_code, flight_number, flight_date)
                join price p using (airline_code, flight_number, flight_date, seat_class)
                where b.email = %s
                order by b.booking_id desc, f.departure_time""", (session["email"],))
    grouped = [dict(id=k, flights=list(v)) for k, v in groupby(rows, key=lambda r: r["booking_id"])]
    for b in grouped:
        b["total"] = sum(f["amount"] for f in b["flights"])
    return render_template("bookings.html", bookings=grouped)


@app.post("/bookings/<int:bid>/cancel")
@login_required
def cancel(bid):
    if write("delete from booking where booking_id = %s and email = %s", (bid, session["email"])):
        flash(f"booking #{bid} cancelled")
    return redirect(url_for("bookings"))


if __name__ == "__main__":
    app.run(debug=True)
