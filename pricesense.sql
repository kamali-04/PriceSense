DROP VIEW IF EXISTS stg_transactions;
CREATE VIEW stg_transactions AS
WITH typed AS (
    SELECT order_id, user_id, product_id,
           CAST(price    AS REAL) AS price,
           CAST(quantity AS REAL) AS quantity,
           timestamp, channel,
           ROW_NUMBER() OVER (PARTITION BY order_id ORDER BY timestamp) AS rn
    FROM transactions
)
SELECT order_id, user_id, product_id, price, quantity, timestamp, channel
FROM typed
WHERE rn = 1                              
  AND price    > 0 AND price    <= 500    
  AND quantity > 0 AND quantity <= 100;   

DROP VIEW IF EXISTS dim_product;
CREATE VIEW dim_product AS
SELECT product_id,
       CASE
         WHEN LOWER(TRIM(category)) IN ('proten shake','protein shake') THEN 'Protein Shake'
         WHEN LOWER(TRIM(category)) = 'protein bar'                     THEN 'Protein Bar'
         WHEN TRIM(category) = '' OR category IS NULL                   THEN 'Uncategorised'
         ELSE TRIM(category)
       END                AS category,
       LOWER(claims)      AS claims,       
       pack_size
FROM product_metadata;

DROP VIEW IF EXISTS fact_sales;
CREATE VIEW fact_sales AS
SELECT t.order_id, t.price, t.quantity, t.price * t.quantity AS revenue, t.channel,
       p.category, p.claims, p.pack_size,
       COALESCE(NULLIF(c.persona,''),'unknown') AS persona,
       c.trend_affinity, c.income_bracket,
       CASE
         WHEN g.state IN ('NY','New York')          THEN 'New York'
         WHEN g.state IN ('California','Calfornia')  THEN 'California'
         WHEN g.state IS NULL                        THEN 'Unknown'
         ELSE g.state
       END                                AS state,
       COALESCE(g.city_tier,'Unknown')    AS city_tier,
       COALESCE(g.occasion,'Unknown')     AS occasion
FROM stg_transactions t
JOIN dim_product            p ON t.product_id = p.product_id
LEFT JOIN consumer_insights c ON t.user_id    = c.user_id
LEFT JOIN geography_occasion g ON t.order_id   = g.order_id;

SELECT (SELECT COUNT(*) FROM transactions)                                  AS raw_rows,
       (SELECT COUNT(*) FROM stg_transactions)                             AS clean_rows,
       (SELECT COUNT(*) FROM transactions)-(SELECT COUNT(*) FROM stg_transactions) AS dropped,
       (SELECT ROUND(SUM(revenue))  FROM fact_sales)                       AS clean_revenue,
       (SELECT ROUND(SUM(revenue)/SUM(quantity),2) FROM fact_sales)        AS avg_unit_price;



WITH b AS (SELECT *, NTILE(10) OVER (ORDER BY price) AS decile FROM fact_sales)
SELECT decile,
       ROUND(MIN(price),2) AS band_min, ROUND(MAX(price),2) AS band_max,
       ROUND(AVG(price),2) AS band_avg,
       COUNT(*) AS txns, ROUND(SUM(quantity)) AS units, ROUND(SUM(revenue)) AS revenue,
       ROUND(100.0*SUM(revenue)/(SELECT SUM(revenue) FROM b),1) AS pct_of_revenue
FROM b GROUP BY decile ORDER BY decile;

WITH b AS (SELECT NTILE(10) OVER (ORDER BY price) d, price, quantity FROM fact_sales),
a AS (SELECT d, AVG(price) p, SUM(quantity) q FROM b GROUP BY d),
s AS (SELECT d, p, q, LAG(p) OVER (ORDER BY d) pp, LAG(q) OVER (ORDER BY d) qp FROM a)
SELECT d AS decile, ROUND(p,2) AS avg_price, ROUND(q) AS units,
       ROUND(100.0*(q-qp)/qp,1) AS demand_pct_change,
       ROUND(((q-qp)/((q+qp)/2.0))/NULLIF((p-pp)/((p+pp)/2.0),0),2) AS arc_elasticity,
       CASE WHEN 100.0*(q-qp)/qp <= -10 THEN 'demand softens >10%' ELSE '' END AS flag
FROM s WHERE pp IS NOT NULL ORDER BY d;

WITH b AS (
    SELECT persona, price, quantity,
           NTILE(5) OVER (PARTITION BY persona ORDER BY price) AS quintile
    FROM fact_sales WHERE persona IN ('fitness','budget','premium','casual')),
a AS (SELECT persona, quintile, AVG(price) p, SUM(quantity) q FROM b GROUP BY persona, quintile)
SELECT persona, quintile, ROUND(p,2) AS avg_price, ROUND(q) AS units,
       ROUND(100.0*(q-LAG(q) OVER (PARTITION BY persona ORDER BY quintile))
             /LAG(q) OVER (PARTITION BY persona ORDER BY quintile),1) AS demand_pct_change
FROM a ORDER BY persona, quintile;


SELECT label, ROUND(AVG(price),2) AS avg_price,
       ROUND(SUM(quantity)) AS units, ROUND(SUM(revenue)) AS revenue
FROM (
  SELECT CASE
    WHEN claims LIKE '%protein%'     THEN 'protein'
    WHEN claims LIKE '%clean-label%' THEN 'clean-label'
    WHEN claims LIKE '%plant-based%' THEN 'plant-based'
    WHEN claims LIKE '%low-sugar%'   THEN 'low-sugar'
    WHEN claims LIKE '%keto%'        THEN 'keto'
    ELSE 'other/none' END AS label, price, quantity, revenue
  FROM fact_sales)
GROUP BY label ORDER BY avg_price DESC;


SELECT state, COUNT(*) AS txns, ROUND(AVG(price),2) AS avg_price,
       ROUND(SUM(quantity)) AS units, ROUND(SUM(revenue)) AS revenue
FROM fact_sales WHERE state <> 'Unknown' GROUP BY state ORDER BY revenue DESC;


SELECT city_tier, COUNT(*) AS txns, ROUND(AVG(price),2) AS avg_price,
       ROUND(SUM(quantity)) AS units, ROUND(SUM(revenue)) AS revenue
FROM fact_sales GROUP BY city_tier ORDER BY city_tier;


SELECT occasion, COUNT(*) AS txns, ROUND(AVG(price),2) AS avg_price,
       ROUND(SUM(quantity)) AS units, ROUND(SUM(revenue)) AS revenue
FROM fact_sales WHERE occasion <> 'Unknown' GROUP BY occasion ORDER BY revenue DESC;

WITH b AS (SELECT persona, NTILE(10) OVER (PARTITION BY persona ORDER BY price) band,
                  price, quantity, revenue FROM fact_sales
           WHERE persona IN ('fitness','budget','premium','casual')),
a AS (SELECT persona, band, ROUND(AVG(price),2) bp, SUM(quantity) u, SUM(revenue) r
      FROM b GROUP BY persona, band),
rk AS (SELECT *, RANK() OVER (PARTITION BY persona ORDER BY r DESC) rr,
                 RANK() OVER (PARTITION BY persona ORDER BY u DESC) vr FROM a)
SELECT persona,
       MAX(CASE WHEN rr=1 THEN bp END)        AS revenue_max_price,
       MAX(CASE WHEN rr=1 THEN ROUND(r) END)  AS revenue_at_that_price,
       MAX(CASE WHEN vr=1 THEN bp END)        AS volume_max_price
FROM rk GROUP BY persona;

SELECT ROUND(MIN(CAST(price AS REAL)),2) AS comp_min,
       ROUND(AVG(CAST(price AS REAL)),2) AS comp_avg,
       ROUND(MAX(CAST(price AS REAL)),2) AS comp_max, COUNT(*) AS quotes
FROM competitor_pricing WHERE price <> '';


