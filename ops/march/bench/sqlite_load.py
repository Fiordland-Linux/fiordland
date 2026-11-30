import sqlite3

db = sqlite3.connect(":memory:")
db.executescript("""
create table t(a integer, b integer, c text);
with recursive n(i) as (select 1 union all select i + 1 from n where i < 400000)
insert into t select i, (i * 7919) % 100003, printf('%08x-%d', (i * 2654435761) % 4294967296, i % 97) from n;
create index tb on t(b);
create index tc on t(c);
""")
for _ in range(3):
    db.execute("select count(*), sum(a), max(c) from t where b between 1000 and 90000").fetchall()
    db.execute("select b % 1000, count(*), avg(a) from t group by 1 order by 3 desc limit 20").fetchall()
    db.execute("select count(*) from t x join t y on x.b = y.a where y.c like '%-5'").fetchall()
    db.execute("select c from t order by c desc limit 5 offset 1000").fetchall()
db.execute("delete from t where a % 3 = 0")
db.execute("vacuum")
