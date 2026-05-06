USE HAP780

-- Step 1: Create a variable that calculates the date as a reference to the number of day since the beginning of the data 
-- in the claims and the drug tables. 

ALTER TABLE DBO.CLAIMS add formatted_date int;

UPDATE DBO.CLAIMS SET formatted_date = ((cast(substring(year,2,1) as int) - 1)*365 + cast(claim_days as int));

SELECT 
    patient_id,
    months,
    drug_count,
    year,
    DATEPART(dayofyear, 
        DATEFROMPARTS(2023, CAST(LEFT(months, 2) AS INT) + 1, 1)
    ) AS day_of_year
into #drugDateCalculator
FROM drugcount;

--This creates a temp table for the drug data since we don't call it as often so it's not as crucial to incorporate the
--dates into the main table itself
Select *,  ((cast(substring(year,2,1) as int) - 1)*365 + day_of_year) as formatted_date
into #drugCountWithDates
from #drugDateCalculator;

/* Step 2: Create a table of participants who have at least 6 months of records in their data */ 
drop table if exists #maxAndMinServiceTimes
  select patient_id,
  min(formatted_date) as first_service_date,
  max(formatted_date) as last_service_date
  into #maxAndMinServiceTimes
  from dbo.claims
  GROUP by patient_id

  drop table if exists #patientswith6months
  select * into #patientswith6months
  from #maxAndMinServiceTimes
  WHERE (last_service_date - first_service_date) >= 180


-- Checking to see how long the maximum length of time in our data is. Verified that all 3 years are included
select (last_service_date - first_service_date) 'as length of time' from #patientswith6months
ORDER BY (last_service_date - first_service_date) DESC



/*Step 3: Run Esther's Code limited to the group of patients with > 6 months in their record & with sliding windows
for temporal mining. This will give us a prediction window of 6 months for hospitalization.

THE FOLLOWING BLOCK OF CODE CREATES THE FIRST 6 MONTH SLIDING WINDOW. 

In order to capture a 6 month window of data, I set the parameters for the formatted date to less than or equal to 182 days 
after the first date of service (minimum service date) in the record for the individual. 

Note: Since we have 3 years of data,
this needs to be repeated 6 times to create all of our windows.

For the next round, we will do > 182 and <= 365 and then slide it forward

Time block one query creates the table which is our final temporal flat file.
For subsequent time blocks, at the bottom of each block of code, there is an append command to add it to the table. 

NOTE: EACH TIME SERIES CODE HAS TO BE RUN INDEPENDENTLY OR ELSE THE TEMP TABLES THROW ERRORS. 
Multiple #Temporay Tables can't be created with the same name in a single execution, so you have to do time series 1 and 
let it finish before you start series 2, etc.

A better way to do this would be to have the tables be reflective of the time series they're in (ie: #atientOutcomesS1,
#atientOutcomesS2, etc) but I didn't have a chance to update all of that code.

Could also potentially do this with a loop but those are tricky in SQL and for our timeline this way is better. 
In python this should def be a loop and not 6 separate calls, for whatever that is worth.


*/

drop table if exists #patientOutcomes1
SELECT 
    a.patient_id,
    MAX(CASE 
            WHEN a.los IS NOT NULL 
                    AND LTRIM(RTRIM(los)) <> '' 
            THEN 1 ELSE 0 
        END) AS had_inpatient
    into #patientOutcomes1
    FROM dbo.claims a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date <= (b.first_service_date + 182) 
    GROUP BY a.patient_id


drop table if exists #claim_features1

SELECT
        a.patient_id,
        COUNT(*) AS total_claims,
        COUNT(DISTINCT a.provider) AS unique_providers,
        COUNT(DISTINCT a.plcsrvc) AS unique_place_service,
        COUNT(DISTINCT a.year) AS years_observed,
        AVG(CAST(a.claim_days AS FLOAT)) AS avg_claim_days,
        MAX(a.claim_days) AS max_claim_days
    INTO #claim_features1
    FROM dbo.claims a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date <= (b.first_service_date + 182) 
    GROUP BY a.patient_id

drop table if exists #member_features1

    SELECT
        a.patient_id,
        MAX(CASE 
                WHEN a.age = '90+' THEN 90
                ELSE TRY_CONVERT(INT, age)
            END) AS age,
        MAX(a.race) AS race,
        MAX(a.sex) AS sex
    into #member_features1
    FROM dbo.members a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    GROUP BY a.patient_id


drop table if exists #diagnosis_features1 

    SELECT
        c.patient_id,
        COUNT(*) AS total_diagnoses,
        COUNT(DISTINCT d.diagnosis) AS unique_diagnoses
    INTO #diagnosis_features1
    FROM dbo.claims c
    LEFT JOIN dbo.diagnoses d
        ON c.claim_id = d.claim_id
     INNER JOIN #patientswith6months b 
    ON c.patient_id = b.patient_id
    WHERE c.formatted_date <= (b.first_service_date + 182) 
    GROUP BY c.patient_id

drop table if exists #procedure_features1 

    SELECT
        c.patient_id,
        COUNT(*) AS total_procedures,
        COUNT(DISTINCT p.hcpcs) AS unique_hcpcs,
        COUNT(DISTINCT p.hcpcs_grp) AS unique_procedure_groups
    INTO #procedure_features1
    FROM dbo.claims c
    LEFT JOIN dbo.procedures p
        ON c.claim_id = p.claim_id
    INNER JOIN #patientswith6months b 
    ON c.patient_id = b.patient_id
    WHERE c.formatted_date <= (b.first_service_date + 182) 
    GROUP BY c.patient_id

drop table if exists #drug_features1 

    SELECT
        a.patient_id,
        SUM(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END) AS total_drug_count,
        AVG(CAST(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END AS FLOAT)) AS avg_drug_count,
        MAX(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END) AS max_drug_count
    INTO #drug_features1
    FROM #drugCountWithDates a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date <= (b.first_service_date + 182) 
    GROUP BY a.patient_id

    /* Here I am creating a table that has the elix codes */
drop table if exists #ElixbyPatient1

SELECT c.patient_id
,max(case when [diagnosis] = 'ELIX1' then 1 else 0 end) as 	ELIX1
,max(case when [diagnosis] = 'ELIX10' then 1 else 0 end) as 	ELIX10
,max(case when [diagnosis] = 'ELIX11' then 1 else 0 end) as 	ELIX11
,max(case when [diagnosis] = 'ELIX12' then 1 else 0 end) as 	ELIX12
,max(case when [diagnosis] = 'ELIX13' then 1 else 0 end) as 	ELIX13
,max(case when [diagnosis] = 'ELIX14' then 1 else 0 end) as 	ELIX14
,max(case when [diagnosis] = 'ELIX15' then 1 else 0 end) as 	ELIX15
,max(case when [diagnosis] = 'ELIX16' then 1 else 0 end) as 	ELIX16
,max(case when [diagnosis] = 'ELIX17' then 1 else 0 end) as 	ELIX17
,max(case when [diagnosis] = 'ELIX18' then 1 else 0 end) as 	ELIX18
,max(case when [diagnosis] = 'ELIX19' then 1 else 0 end) as 	ELIX19
,max(case when [diagnosis] = 'ELIX2' then 1 else 0 end) as 	ELIX2
,max(case when [diagnosis] = 'ELIX20' then 1 else 0 end) as 	ELIX20
,max(case when [diagnosis] = 'ELIX21' then 1 else 0 end) as 	ELIX21
,max(case when [diagnosis] = 'ELIX22' then 1 else 0 end) as 	ELIX22
,max(case when [diagnosis] = 'ELIX23' then 1 else 0 end) as 	ELIX23
,max(case when [diagnosis] = 'ELIX24' then 1 else 0 end) as 	ELIX24
,max(case when [diagnosis] = 'ELIX25' then 1 else 0 end) as 	ELIX25
,max(case when [diagnosis] = 'ELIX26' then 1 else 0 end) as 	ELIX26
,max(case when [diagnosis] = 'ELIX27' then 1 else 0 end) as 	ELIX27
,max(case when [diagnosis] = 'ELIX28' then 1 else 0 end) as 	ELIX28
,max(case when [diagnosis] = 'ELIX29' then 1 else 0 end) as 	ELIX29
,max(case when [diagnosis] = 'ELIX3' then 1 else 0 end) as 	ELIX3
,max(case when [diagnosis] = 'ELIX4' then 1 else 0 end) as 	ELIX4
,max(case when [diagnosis] = 'ELIX5' then 1 else 0 end) as 	ELIX5
,max(case when [diagnosis] = 'ELIX6' then 1 else 0 end) as 	ELIX6
,max(case when [diagnosis] = 'ELIX7' then 1 else 0 end) as 	ELIX7
,max(case when [diagnosis] = 'ELIX8' then 1 else 0 end) as 	ELIX8
,max(case when [diagnosis] = 'ELIX9' then 1 else 0 end) as 	ELIX9 
into #ElixbyPatient1
  FROM [dbo].[diagnoses] d
  JOIN [dbo].[claims] c on d.claim_id = c.claim_id
  INNER JOIN #patientswith6months b 
  ON c.patient_id = b.patient_id
  WHERE c.formatted_date <= (b.first_service_date + 182) 
  group by c.patient_id

DROP TABLE IF EXISTS #testpatient_modeling_dataset1;

SELECT
    el.*,
    m.age,
    m.race,
    m.sex,
    cf.total_claims,
    cf.unique_providers,
    cf.unique_place_service,
    cf.years_observed,
    cf.avg_claim_days,
    cf.max_claim_days,
    df.total_diagnoses,
    df.unique_diagnoses,
    pf.total_procedures,
    pf.unique_hcpcs,
    pf.unique_procedure_groups,
    dr.total_drug_count,
    dr.avg_drug_count,
    dr.max_drug_count,
    o.had_inpatient,
    'TimeSeries1' AS timeSeries
INTO dbo.Temporal_Data_Patient_Modeling_FINAL
FROM #patientOutcomes1 o
LEFT JOIN #claim_features1 cf
    ON o.patient_id = cf.patient_id
LEFT JOIN #member_features1 m
    ON o.patient_id = m.patient_id
LEFT JOIN #diagnosis_features1 df
    ON o.patient_id = df.patient_id
LEFT JOIN #procedure_features1 pf
    ON o.patient_id = pf.patient_id
LEFT JOIN #drug_features1 dr
    ON o.patient_id = dr.patient_id
LEFT JOIN #ElixbyPatient1 el
    ON o.patient_id = el.patient_id;


/*
THIS IS TIME SERIES NUMBER TWO - COVERING > 182 days but <= 365 
*/

drop table if exists #patientOutcomes2
SELECT 
    a.patient_id,
    MAX(CASE 
            WHEN a.los IS NOT NULL 
                    AND LTRIM(RTRIM(los)) <> '' 
            THEN 1 ELSE 0 
        END) AS had_inpatient
    into #patientOutcomes2
    FROM dbo.claims a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date >= (b.first_service_date + 182) AND a.formatted_date <= (b.first_service_date + 365) 
    GROUP BY a.patient_id


drop table if exists #claim_features2

SELECT
        a.patient_id,
        COUNT(*) AS total_claims,
        COUNT(DISTINCT a.provider) AS unique_providers,
        COUNT(DISTINCT a.plcsrvc) AS unique_place_service,
        COUNT(DISTINCT a.year) AS years_observed,
        AVG(CAST(a.claim_days AS FLOAT)) AS avg_claim_days,
        MAX(a.claim_days) AS max_claim_days
    INTO #claim_features2
    FROM dbo.claims a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date >= (b.first_service_date + 182) AND a.formatted_date <= (b.first_service_date + 365)
    GROUP BY a.patient_id

drop table if exists #member_features2 

    SELECT
        a.patient_id,
        MAX(CASE 
                WHEN a.age = '90+' THEN 90
                ELSE TRY_CONVERT(INT, age)
            END) AS age,
        MAX(a.race) AS race,
        MAX(a.sex) AS sex
    into #member_features2
    FROM dbo.members a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    GROUP BY a.patient_id


drop table if exists #diagnosis_features2 

    SELECT
        c.patient_id,
        COUNT(*) AS total_diagnoses,
        COUNT(DISTINCT d.diagnosis) AS unique_diagnoses
    INTO #diagnosis_features2
    FROM dbo.claims c
    LEFT JOIN dbo.diagnoses d
        ON c.claim_id = d.claim_id
     INNER JOIN #patientswith6months b 
    ON c.patient_id = b.patient_id
    WHERE c.formatted_date >= (b.first_service_date + 182) AND c.formatted_date <= (b.first_service_date + 365)
    GROUP BY c.patient_id

drop table if exists #procedure_features2 

    SELECT
        c.patient_id,
        COUNT(*) AS total_procedures,
        COUNT(DISTINCT p.hcpcs) AS unique_hcpcs,
        COUNT(DISTINCT p.hcpcs_grp) AS unique_procedure_groups
    INTO #procedure_features2
    FROM dbo.claims c
    LEFT JOIN dbo.procedures p
        ON c.claim_id = p.claim_id
    INNER JOIN #patientswith6months b 
    ON c.patient_id = b.patient_id
    WHERE c.formatted_date >= (b.first_service_date + 182) AND c.formatted_date <= (b.first_service_date + 365)
    GROUP BY c.patient_id

drop table if exists #drug_features2 

    SELECT
        a.patient_id,
        SUM(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END) AS total_drug_count,
        AVG(CAST(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END AS FLOAT)) AS avg_drug_count,
        MAX(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END) AS max_drug_count
    INTO #drug_features2
    FROM #drugCountWithDates a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date >= (b.first_service_date + 182) AND a.formatted_date <= (b.first_service_date + 365)
    GROUP BY a.patient_id

    /* Here I am creating a table that has the elix codes */
drop table if exists #ElixbyPatient2

SELECT c.patient_id
,max(case when [diagnosis] = 'ELIX1' then 1 else 0 end) as 	ELIX1
,max(case when [diagnosis] = 'ELIX10' then 1 else 0 end) as 	ELIX10
,max(case when [diagnosis] = 'ELIX11' then 1 else 0 end) as 	ELIX11
,max(case when [diagnosis] = 'ELIX12' then 1 else 0 end) as 	ELIX12
,max(case when [diagnosis] = 'ELIX13' then 1 else 0 end) as 	ELIX13
,max(case when [diagnosis] = 'ELIX14' then 1 else 0 end) as 	ELIX14
,max(case when [diagnosis] = 'ELIX15' then 1 else 0 end) as 	ELIX15
,max(case when [diagnosis] = 'ELIX16' then 1 else 0 end) as 	ELIX16
,max(case when [diagnosis] = 'ELIX17' then 1 else 0 end) as 	ELIX17
,max(case when [diagnosis] = 'ELIX18' then 1 else 0 end) as 	ELIX18
,max(case when [diagnosis] = 'ELIX19' then 1 else 0 end) as 	ELIX19
,max(case when [diagnosis] = 'ELIX2' then 1 else 0 end) as 	ELIX2
,max(case when [diagnosis] = 'ELIX20' then 1 else 0 end) as 	ELIX20
,max(case when [diagnosis] = 'ELIX21' then 1 else 0 end) as 	ELIX21
,max(case when [diagnosis] = 'ELIX22' then 1 else 0 end) as 	ELIX22
,max(case when [diagnosis] = 'ELIX23' then 1 else 0 end) as 	ELIX23
,max(case when [diagnosis] = 'ELIX24' then 1 else 0 end) as 	ELIX24
,max(case when [diagnosis] = 'ELIX25' then 1 else 0 end) as 	ELIX25
,max(case when [diagnosis] = 'ELIX26' then 1 else 0 end) as 	ELIX26
,max(case when [diagnosis] = 'ELIX27' then 1 else 0 end) as 	ELIX27
,max(case when [diagnosis] = 'ELIX28' then 1 else 0 end) as 	ELIX28
,max(case when [diagnosis] = 'ELIX29' then 1 else 0 end) as 	ELIX29
,max(case when [diagnosis] = 'ELIX3' then 1 else 0 end) as 	ELIX3
,max(case when [diagnosis] = 'ELIX4' then 1 else 0 end) as 	ELIX4
,max(case when [diagnosis] = 'ELIX5' then 1 else 0 end) as 	ELIX5
,max(case when [diagnosis] = 'ELIX6' then 1 else 0 end) as 	ELIX6
,max(case when [diagnosis] = 'ELIX7' then 1 else 0 end) as 	ELIX7
,max(case when [diagnosis] = 'ELIX8' then 1 else 0 end) as 	ELIX8
,max(case when [diagnosis] = 'ELIX9' then 1 else 0 end) as 	ELIX9 
into #ElixbyPatient2
  FROM [dbo].[diagnoses] d
  JOIN [dbo].[claims] c on d.claim_id = c.claim_id
  INNER JOIN #patientswith6months b 
  ON c.patient_id = b.patient_id
    WHERE c.formatted_date >= (b.first_service_date + 182) AND c.formatted_date <= (b.first_service_date + 365)
    group by c.patient_id


INSERT INTO Temporal_Data_Patient_Modeling_FINAL (patient_id, ELIX1, ELIX10, ELIX11, ELIX12, ELIX13, ELIX14, ELIX15,
ELIX16, ELIX17, ELIX18, ELIX19, ELIX2, ELIX20, ELIX21, ELIX22, ELIX23, ELIX24, ELIX25, ELIX26, ELIX27, ELIX28, ELIX29,
ELIX3, ELIX4, ELIX5, ELIX6, ELIX7, ELIX8, ELIX9, age, race, sex, total_claims, unique_providers, 
unique_place_service, years_observed, avg_claim_days, max_claim_days, total_diagnoses, unique_diagnoses,
total_procedures, unique_hcpcs, unique_procedure_groups, total_drug_count, 
avg_drug_count, max_drug_count, had_inpatient, timeSeries)
SELECT
    el.patient_id, 
    el.ELIX1, 
    el.ELIX10, 
    el.ELIX11, 
    el.ELIX12, 
    el.ELIX13, 
    el.ELIX14, 
    el.ELIX15,
    el.ELIX16, 
    el.ELIX17, 
    el.ELIX18, 
    el.ELIX19, 
    el.ELIX2, 
    el.ELIX20, 
    el.ELIX21, 
    el.ELIX22, 
    el.ELIX23, 
    el.ELIX24, 
    el.ELIX25, 
    el.ELIX26, 
    el.ELIX27, 
    el.ELIX28, 
    el.ELIX29,
    el.ELIX3, 
    el.ELIX4, 
    el.ELIX5, 
    el.ELIX6, 
    el.ELIX7, 
    el.ELIX8, 
    el.ELIX9,
    m.age,
    m.race,
    m.sex,
    cf.total_claims,
    cf.unique_providers,
    cf.unique_place_service,
    cf.years_observed,
    cf.avg_claim_days,
    cf.max_claim_days,
    df.total_diagnoses,
    df.unique_diagnoses,
    pf.total_procedures,
    pf.unique_hcpcs,
    pf.unique_procedure_groups,
    dr.total_drug_count,
    dr.avg_drug_count,
    dr.max_drug_count,
    o.had_inpatient,
    'TimeSeries2'
FROM #patientOutcomes2 o
LEFT JOIN #claim_features2 cf
    ON o.patient_id = cf.patient_id
LEFT JOIN #member_features2 m
    ON o.patient_id = m.patient_id
LEFT JOIN #diagnosis_features2 df
    ON o.patient_id = df.patient_id
LEFT JOIN #procedure_features2 pf
    ON o.patient_id = pf.patient_id
LEFT JOIN #drug_features2 dr
    ON o.patient_id = dr.patient_id
LEFT JOIN #ElixbyPatient2 el
    ON o.patient_id = el.patient_id;


    /*
THIS IS TIME SERIES NUMBER THREE - COVERING > 365 days but <= 547 
*/

drop table if exists #patientOutcomes3
SELECT 
    a.patient_id,
    MAX(CASE 
            WHEN a.los IS NOT NULL 
                    AND LTRIM(RTRIM(los)) <> '' 
            THEN 1 ELSE 0 
        END) AS had_inpatient
    into #patientOutcomes3
    FROM dbo.claims a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date >= (b.first_service_date + 365) AND a.formatted_date <= (b.first_service_date + 547) 
    GROUP BY a.patient_id


drop table if exists #claim_features3

SELECT
        a.patient_id,
        COUNT(*) AS total_claims,
        COUNT(DISTINCT a.provider) AS unique_providers,
        COUNT(DISTINCT a.plcsrvc) AS unique_place_service,
        COUNT(DISTINCT a.year) AS years_observed,
        AVG(CAST(a.claim_days AS FLOAT)) AS avg_claim_days,
        MAX(a.claim_days) AS max_claim_days
    INTO #claim_features3
    FROM dbo.claims a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date >= (b.first_service_date + 365) AND a.formatted_date <= (b.first_service_date + 547)
    GROUP BY a.patient_id

drop table if exists #member_features3 

    SELECT
        a.patient_id,
        MAX(CASE 
                WHEN a.age = '90+' THEN 90
                ELSE TRY_CONVERT(INT, age)
            END) AS age,
        MAX(a.race) AS race,
        MAX(a.sex) AS sex
    into #member_features3
    FROM dbo.members a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    GROUP BY a.patient_id


drop table if exists #diagnosis_features3 

    SELECT
        c.patient_id,
        COUNT(*) AS total_diagnoses,
        COUNT(DISTINCT d.diagnosis) AS unique_diagnoses
    INTO #diagnosis_features3
    FROM dbo.claims c
    LEFT JOIN dbo.diagnoses d
        ON c.claim_id = d.claim_id
     INNER JOIN #patientswith6months b 
    ON c.patient_id = b.patient_id
    WHERE c.formatted_date >= (b.first_service_date + 365) AND c.formatted_date <= (b.first_service_date + 547)
    GROUP BY c.patient_id

drop table if exists #procedure_features3 

    SELECT
        c.patient_id,
        COUNT(*) AS total_procedures,
        COUNT(DISTINCT p.hcpcs) AS unique_hcpcs,
        COUNT(DISTINCT p.hcpcs_grp) AS unique_procedure_groups
    INTO #procedure_features3
    FROM dbo.claims c
    LEFT JOIN dbo.procedures p
        ON c.claim_id = p.claim_id
    INNER JOIN #patientswith6months b 
    ON c.patient_id = b.patient_id
    WHERE c.formatted_date >= (b.first_service_date + 365) AND c.formatted_date <= (b.first_service_date + 547)
    GROUP BY c.patient_id

drop table if exists #drug_features3 

    SELECT
        a.patient_id,
        SUM(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END) AS total_drug_count,
        AVG(CAST(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END AS FLOAT)) AS avg_drug_count,
        MAX(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END) AS max_drug_count
    INTO #drug_features3
    FROM #drugCountWithDates a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date >= (b.first_service_date + 365) AND a.formatted_date <= (b.first_service_date + 547)
    GROUP BY a.patient_id

    /* Here I am creating a table that has the elix codes */
drop table if exists #ElixbyPatient3

SELECT c.patient_id
,max(case when [diagnosis] = 'ELIX1' then 1 else 0 end) as 	ELIX1
,max(case when [diagnosis] = 'ELIX10' then 1 else 0 end) as 	ELIX10
,max(case when [diagnosis] = 'ELIX11' then 1 else 0 end) as 	ELIX11
,max(case when [diagnosis] = 'ELIX12' then 1 else 0 end) as 	ELIX12
,max(case when [diagnosis] = 'ELIX13' then 1 else 0 end) as 	ELIX13
,max(case when [diagnosis] = 'ELIX14' then 1 else 0 end) as 	ELIX14
,max(case when [diagnosis] = 'ELIX15' then 1 else 0 end) as 	ELIX15
,max(case when [diagnosis] = 'ELIX16' then 1 else 0 end) as 	ELIX16
,max(case when [diagnosis] = 'ELIX17' then 1 else 0 end) as 	ELIX17
,max(case when [diagnosis] = 'ELIX18' then 1 else 0 end) as 	ELIX18
,max(case when [diagnosis] = 'ELIX19' then 1 else 0 end) as 	ELIX19
,max(case when [diagnosis] = 'ELIX2' then 1 else 0 end) as 	ELIX2
,max(case when [diagnosis] = 'ELIX20' then 1 else 0 end) as 	ELIX20
,max(case when [diagnosis] = 'ELIX21' then 1 else 0 end) as 	ELIX21
,max(case when [diagnosis] = 'ELIX22' then 1 else 0 end) as 	ELIX22
,max(case when [diagnosis] = 'ELIX23' then 1 else 0 end) as 	ELIX23
,max(case when [diagnosis] = 'ELIX24' then 1 else 0 end) as 	ELIX24
,max(case when [diagnosis] = 'ELIX25' then 1 else 0 end) as 	ELIX25
,max(case when [diagnosis] = 'ELIX26' then 1 else 0 end) as 	ELIX26
,max(case when [diagnosis] = 'ELIX27' then 1 else 0 end) as 	ELIX27
,max(case when [diagnosis] = 'ELIX28' then 1 else 0 end) as 	ELIX28
,max(case when [diagnosis] = 'ELIX29' then 1 else 0 end) as 	ELIX29
,max(case when [diagnosis] = 'ELIX3' then 1 else 0 end) as 	ELIX3
,max(case when [diagnosis] = 'ELIX4' then 1 else 0 end) as 	ELIX4
,max(case when [diagnosis] = 'ELIX5' then 1 else 0 end) as 	ELIX5
,max(case when [diagnosis] = 'ELIX6' then 1 else 0 end) as 	ELIX6
,max(case when [diagnosis] = 'ELIX7' then 1 else 0 end) as 	ELIX7
,max(case when [diagnosis] = 'ELIX8' then 1 else 0 end) as 	ELIX8
,max(case when [diagnosis] = 'ELIX9' then 1 else 0 end) as 	ELIX9 
into #ElixbyPatient3
  FROM [dbo].[diagnoses] d
  JOIN [dbo].[claims] c on d.claim_id = c.claim_id
  INNER JOIN #patientswith6months b 
  ON c.patient_id = b.patient_id
    WHERE c.formatted_date >= (b.first_service_date + 365) AND c.formatted_date <= (b.first_service_date + 547)
    group by c.patient_id


INSERT INTO Temporal_Data_Patient_Modeling_FINAL (patient_id, ELIX1, ELIX10, ELIX11, ELIX12, ELIX13, ELIX14, ELIX15,
ELIX16, ELIX17, ELIX18, ELIX19, ELIX2, ELIX20, ELIX21, ELIX22, ELIX23, ELIX24, ELIX25, ELIX26, ELIX27, ELIX28, ELIX29,
ELIX3, ELIX4, ELIX5, ELIX6, ELIX7, ELIX8, ELIX9, age, race, sex, total_claims, unique_providers, 
unique_place_service, years_observed, avg_claim_days, max_claim_days, total_diagnoses, unique_diagnoses,
total_procedures, unique_hcpcs, unique_procedure_groups, total_drug_count, 
avg_drug_count, max_drug_count, had_inpatient, timeSeries)
SELECT
    el.patient_id, 
    el.ELIX1, 
    el.ELIX10, 
    el.ELIX11, 
    el.ELIX12, 
    el.ELIX13, 
    el.ELIX14, 
    el.ELIX15,
    el.ELIX16, 
    el.ELIX17, 
    el.ELIX18, 
    el.ELIX19, 
    el.ELIX2, 
    el.ELIX20, 
    el.ELIX21, 
    el.ELIX22, 
    el.ELIX23, 
    el.ELIX24, 
    el.ELIX25, 
    el.ELIX26, 
    el.ELIX27, 
    el.ELIX28, 
    el.ELIX29,
    el.ELIX3, 
    el.ELIX4, 
    el.ELIX5, 
    el.ELIX6, 
    el.ELIX7, 
    el.ELIX8, 
    el.ELIX9,
    m.age,
    m.race,
    m.sex,
    cf.total_claims,
    cf.unique_providers,
    cf.unique_place_service,
    cf.years_observed,
    cf.avg_claim_days,
    cf.max_claim_days,
    df.total_diagnoses,
    df.unique_diagnoses,
    pf.total_procedures,
    pf.unique_hcpcs,
    pf.unique_procedure_groups,
    dr.total_drug_count,
    dr.avg_drug_count,
    dr.max_drug_count,
    o.had_inpatient,
    'TimeSeries3'
FROM #patientOutcomes3 o
LEFT JOIN #claim_features3 cf
    ON o.patient_id = cf.patient_id
LEFT JOIN #member_features3 m
    ON o.patient_id = m.patient_id
LEFT JOIN #diagnosis_features3 df
    ON o.patient_id = df.patient_id
LEFT JOIN #procedure_features3 pf
    ON o.patient_id = pf.patient_id
LEFT JOIN #drug_features3 dr
    ON o.patient_id = dr.patient_id
LEFT JOIN #ElixbyPatient3 el
    ON o.patient_id = el.patient_id;

/*
THIS IS TIME SERIES NUMBER FOUR - COVERING > 547 days but <= 730 
*/

drop table if exists #patientOutcomes4
SELECT 
    a.patient_id,
    MAX(CASE 
            WHEN a.los IS NOT NULL 
                    AND LTRIM(RTRIM(los)) <> '' 
            THEN 1 ELSE 0 
        END) AS had_inpatient
    into #patientOutcomes4
    FROM dbo.claims a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date >= (b.first_service_date + 547) AND a.formatted_date <= (b.first_service_date + 730) 
    GROUP BY a.patient_id


drop table if exists #claim_features4

SELECT
        a.patient_id,
        COUNT(*) AS total_claims,
        COUNT(DISTINCT a.provider) AS unique_providers,
        COUNT(DISTINCT a.plcsrvc) AS unique_place_service,
        COUNT(DISTINCT a.year) AS years_observed,
        AVG(CAST(a.claim_days AS FLOAT)) AS avg_claim_days,
        MAX(a.claim_days) AS max_claim_days
    INTO #claim_features4
    FROM dbo.claims a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date >= (b.first_service_date + 547) AND a.formatted_date <= (b.first_service_date + 730)
    GROUP BY a.patient_id

drop table if exists #member_features4 

    SELECT
        a.patient_id,
        MAX(CASE 
                WHEN a.age = '90+' THEN 90
                ELSE TRY_CONVERT(INT, age)
            END) AS age,
        MAX(a.race) AS race,
        MAX(a.sex) AS sex
    into #member_features4
    FROM dbo.members a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    GROUP BY a.patient_id


drop table if exists #diagnosis_features4 

    SELECT
        c.patient_id,
        COUNT(*) AS total_diagnoses,
        COUNT(DISTINCT d.diagnosis) AS unique_diagnoses
    INTO #diagnosis_features4
    FROM dbo.claims c
    LEFT JOIN dbo.diagnoses d
        ON c.claim_id = d.claim_id
     INNER JOIN #patientswith6months b 
    ON c.patient_id = b.patient_id
    WHERE c.formatted_date >= (b.first_service_date + 547) AND c.formatted_date <= (b.first_service_date + 730)
    GROUP BY c.patient_id

drop table if exists #procedure_features4 

    SELECT
        c.patient_id,
        COUNT(*) AS total_procedures,
        COUNT(DISTINCT p.hcpcs) AS unique_hcpcs,
        COUNT(DISTINCT p.hcpcs_grp) AS unique_procedure_groups
    INTO #procedure_features4
    FROM dbo.claims c
    LEFT JOIN dbo.procedures p
        ON c.claim_id = p.claim_id
    INNER JOIN #patientswith6months b 
    ON c.patient_id = b.patient_id
    WHERE c.formatted_date >= (b.first_service_date + 547) AND c.formatted_date <= (b.first_service_date + 730)
    GROUP BY c.patient_id

drop table if exists #drug_features4

    SELECT
        a.patient_id,
        SUM(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END) AS total_drug_count,
        AVG(CAST(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END AS FLOAT)) AS avg_drug_count,
        MAX(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END) AS max_drug_count
    INTO #drug_features4
    FROM #drugCountWithDates a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date >= (b.first_service_date + 547) AND a.formatted_date <= (b.first_service_date + 730)
    GROUP BY a.patient_id

    /* Here I am creating a table that has the elix codes */
drop table if exists #ElixbyPatient4

SELECT c.patient_id
,max(case when [diagnosis] = 'ELIX1' then 1 else 0 end) as 	ELIX1
,max(case when [diagnosis] = 'ELIX10' then 1 else 0 end) as 	ELIX10
,max(case when [diagnosis] = 'ELIX11' then 1 else 0 end) as 	ELIX11
,max(case when [diagnosis] = 'ELIX12' then 1 else 0 end) as 	ELIX12
,max(case when [diagnosis] = 'ELIX13' then 1 else 0 end) as 	ELIX13
,max(case when [diagnosis] = 'ELIX14' then 1 else 0 end) as 	ELIX14
,max(case when [diagnosis] = 'ELIX15' then 1 else 0 end) as 	ELIX15
,max(case when [diagnosis] = 'ELIX16' then 1 else 0 end) as 	ELIX16
,max(case when [diagnosis] = 'ELIX17' then 1 else 0 end) as 	ELIX17
,max(case when [diagnosis] = 'ELIX18' then 1 else 0 end) as 	ELIX18
,max(case when [diagnosis] = 'ELIX19' then 1 else 0 end) as 	ELIX19
,max(case when [diagnosis] = 'ELIX2' then 1 else 0 end) as 	ELIX2
,max(case when [diagnosis] = 'ELIX20' then 1 else 0 end) as 	ELIX20
,max(case when [diagnosis] = 'ELIX21' then 1 else 0 end) as 	ELIX21
,max(case when [diagnosis] = 'ELIX22' then 1 else 0 end) as 	ELIX22
,max(case when [diagnosis] = 'ELIX23' then 1 else 0 end) as 	ELIX23
,max(case when [diagnosis] = 'ELIX24' then 1 else 0 end) as 	ELIX24
,max(case when [diagnosis] = 'ELIX25' then 1 else 0 end) as 	ELIX25
,max(case when [diagnosis] = 'ELIX26' then 1 else 0 end) as 	ELIX26
,max(case when [diagnosis] = 'ELIX27' then 1 else 0 end) as 	ELIX27
,max(case when [diagnosis] = 'ELIX28' then 1 else 0 end) as 	ELIX28
,max(case when [diagnosis] = 'ELIX29' then 1 else 0 end) as 	ELIX29
,max(case when [diagnosis] = 'ELIX3' then 1 else 0 end) as 	ELIX3
,max(case when [diagnosis] = 'ELIX4' then 1 else 0 end) as 	ELIX4
,max(case when [diagnosis] = 'ELIX5' then 1 else 0 end) as 	ELIX5
,max(case when [diagnosis] = 'ELIX6' then 1 else 0 end) as 	ELIX6
,max(case when [diagnosis] = 'ELIX7' then 1 else 0 end) as 	ELIX7
,max(case when [diagnosis] = 'ELIX8' then 1 else 0 end) as 	ELIX8
,max(case when [diagnosis] = 'ELIX9' then 1 else 0 end) as 	ELIX9 
into #ElixbyPatient4
  FROM [dbo].[diagnoses] d
  JOIN [dbo].[claims] c on d.claim_id = c.claim_id
  INNER JOIN #patientswith6months b 
  ON c.patient_id = b.patient_id
    WHERE c.formatted_date >= (b.first_service_date + 547) AND c.formatted_date <= (b.first_service_date + 730)
    group by c.patient_id


INSERT INTO Temporal_Data_Patient_Modeling_FINAL (patient_id, ELIX1, ELIX10, ELIX11, ELIX12, ELIX13, ELIX14, ELIX15,
ELIX16, ELIX17, ELIX18, ELIX19, ELIX2, ELIX20, ELIX21, ELIX22, ELIX23, ELIX24, ELIX25, ELIX26, ELIX27, ELIX28, ELIX29,
ELIX3, ELIX4, ELIX5, ELIX6, ELIX7, ELIX8, ELIX9, age, race, sex, total_claims, unique_providers, 
unique_place_service, years_observed, avg_claim_days, max_claim_days, total_diagnoses, unique_diagnoses,
total_procedures, unique_hcpcs, unique_procedure_groups, total_drug_count, 
avg_drug_count, max_drug_count, had_inpatient, timeSeries)
SELECT
    el.patient_id, 
    el.ELIX1, 
    el.ELIX10, 
    el.ELIX11, 
    el.ELIX12, 
    el.ELIX13, 
    el.ELIX14, 
    el.ELIX15,
    el.ELIX16, 
    el.ELIX17, 
    el.ELIX18, 
    el.ELIX19, 
    el.ELIX2, 
    el.ELIX20, 
    el.ELIX21, 
    el.ELIX22, 
    el.ELIX23, 
    el.ELIX24, 
    el.ELIX25, 
    el.ELIX26, 
    el.ELIX27, 
    el.ELIX28, 
    el.ELIX29,
    el.ELIX3, 
    el.ELIX4, 
    el.ELIX5, 
    el.ELIX6, 
    el.ELIX7, 
    el.ELIX8, 
    el.ELIX9,
    m.age,
    m.race,
    m.sex,
    cf.total_claims,
    cf.unique_providers,
    cf.unique_place_service,
    cf.years_observed,
    cf.avg_claim_days,
    cf.max_claim_days,
    df.total_diagnoses,
    df.unique_diagnoses,
    pf.total_procedures,
    pf.unique_hcpcs,
    pf.unique_procedure_groups,
    dr.total_drug_count,
    dr.avg_drug_count,
    dr.max_drug_count,
    o.had_inpatient,
    'TimeSeries4'
FROM #patientOutcomes4 o
LEFT JOIN #claim_features4 cf
    ON o.patient_id = cf.patient_id
LEFT JOIN #member_features4 m
    ON o.patient_id = m.patient_id
LEFT JOIN #diagnosis_features4 df
    ON o.patient_id = df.patient_id
LEFT JOIN #procedure_features4 pf
    ON o.patient_id = pf.patient_id
LEFT JOIN #drug_features4 dr
    ON o.patient_id = dr.patient_id
LEFT JOIN #ElixbyPatient4 el
    ON o.patient_id = el.patient_id;




    /*
THIS IS TIME SERIES NUMBER FIVE - COVERING > 730 days but <= 912 
*/

drop table if exists #patientOutcomes5
SELECT 
    a.patient_id,
    MAX(CASE 
            WHEN a.los IS NOT NULL 
                    AND LTRIM(RTRIM(los)) <> '' 
            THEN 1 ELSE 0 
        END) AS had_inpatient
    into #patientOutcomes5
    FROM dbo.claims a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date >= (b.first_service_date + 730) AND a.formatted_date <= (b.first_service_date + 912) 
    GROUP BY a.patient_id


drop table if exists #claim_features5

SELECT
        a.patient_id,
        COUNT(*) AS total_claims,
        COUNT(DISTINCT a.provider) AS unique_providers,
        COUNT(DISTINCT a.plcsrvc) AS unique_place_service,
        COUNT(DISTINCT a.year) AS years_observed,
        AVG(CAST(a.claim_days AS FLOAT)) AS avg_claim_days,
        MAX(a.claim_days) AS max_claim_days
    INTO #claim_features5
    FROM dbo.claims a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date >= (b.first_service_date + 730) AND a.formatted_date <= (b.first_service_date + 912)
    GROUP BY a.patient_id

drop table if exists #member_features5 

    SELECT
        a.patient_id,
        MAX(CASE 
                WHEN a.age = '90+' THEN 90
                ELSE TRY_CONVERT(INT, age)
            END) AS age,
        MAX(a.race) AS race,
        MAX(a.sex) AS sex
    into #member_features5
    FROM dbo.members a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    GROUP BY a.patient_id


drop table if exists #diagnosis_features5 

    SELECT
        c.patient_id,
        COUNT(*) AS total_diagnoses,
        COUNT(DISTINCT d.diagnosis) AS unique_diagnoses
    INTO #diagnosis_features5
    FROM dbo.claims c
    LEFT JOIN dbo.diagnoses d
        ON c.claim_id = d.claim_id
     INNER JOIN #patientswith6months b 
    ON c.patient_id = b.patient_id
    WHERE c.formatted_date >= (b.first_service_date + 730) AND c.formatted_date <= (b.first_service_date + 912)
    GROUP BY c.patient_id

drop table if exists #procedure_features5 

    SELECT
        c.patient_id,
        COUNT(*) AS total_procedures,
        COUNT(DISTINCT p.hcpcs) AS unique_hcpcs,
        COUNT(DISTINCT p.hcpcs_grp) AS unique_procedure_groups
    INTO #procedure_features5
    FROM dbo.claims c
    LEFT JOIN dbo.procedures p
        ON c.claim_id = p.claim_id
    INNER JOIN #patientswith6months b 
    ON c.patient_id = b.patient_id
    WHERE c.formatted_date >= (b.first_service_date + 730) AND c.formatted_date <= (b.first_service_date + 912)
    GROUP BY c.patient_id

drop table if exists #drug_features5 

    SELECT
        a.patient_id,
        SUM(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END) AS total_drug_count,
        AVG(CAST(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END AS FLOAT)) AS avg_drug_count,
        MAX(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END) AS max_drug_count
    INTO #drug_features5
    FROM #drugCountWithDates a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date >= (b.first_service_date + 730) AND a.formatted_date <= (b.first_service_date + 912)
    GROUP BY a.patient_id

    /* Here I am creating a table that has the elix codes */
drop table if exists #ElixbyPatient5

SELECT c.patient_id
,max(case when [diagnosis] = 'ELIX1' then 1 else 0 end) as 	ELIX1
,max(case when [diagnosis] = 'ELIX10' then 1 else 0 end) as 	ELIX10
,max(case when [diagnosis] = 'ELIX11' then 1 else 0 end) as 	ELIX11
,max(case when [diagnosis] = 'ELIX12' then 1 else 0 end) as 	ELIX12
,max(case when [diagnosis] = 'ELIX13' then 1 else 0 end) as 	ELIX13
,max(case when [diagnosis] = 'ELIX14' then 1 else 0 end) as 	ELIX14
,max(case when [diagnosis] = 'ELIX15' then 1 else 0 end) as 	ELIX15
,max(case when [diagnosis] = 'ELIX16' then 1 else 0 end) as 	ELIX16
,max(case when [diagnosis] = 'ELIX17' then 1 else 0 end) as 	ELIX17
,max(case when [diagnosis] = 'ELIX18' then 1 else 0 end) as 	ELIX18
,max(case when [diagnosis] = 'ELIX19' then 1 else 0 end) as 	ELIX19
,max(case when [diagnosis] = 'ELIX2' then 1 else 0 end) as 	ELIX2
,max(case when [diagnosis] = 'ELIX20' then 1 else 0 end) as 	ELIX20
,max(case when [diagnosis] = 'ELIX21' then 1 else 0 end) as 	ELIX21
,max(case when [diagnosis] = 'ELIX22' then 1 else 0 end) as 	ELIX22
,max(case when [diagnosis] = 'ELIX23' then 1 else 0 end) as 	ELIX23
,max(case when [diagnosis] = 'ELIX24' then 1 else 0 end) as 	ELIX24
,max(case when [diagnosis] = 'ELIX25' then 1 else 0 end) as 	ELIX25
,max(case when [diagnosis] = 'ELIX26' then 1 else 0 end) as 	ELIX26
,max(case when [diagnosis] = 'ELIX27' then 1 else 0 end) as 	ELIX27
,max(case when [diagnosis] = 'ELIX28' then 1 else 0 end) as 	ELIX28
,max(case when [diagnosis] = 'ELIX29' then 1 else 0 end) as 	ELIX29
,max(case when [diagnosis] = 'ELIX3' then 1 else 0 end) as 	ELIX3
,max(case when [diagnosis] = 'ELIX4' then 1 else 0 end) as 	ELIX4
,max(case when [diagnosis] = 'ELIX5' then 1 else 0 end) as 	ELIX5
,max(case when [diagnosis] = 'ELIX6' then 1 else 0 end) as 	ELIX6
,max(case when [diagnosis] = 'ELIX7' then 1 else 0 end) as 	ELIX7
,max(case when [diagnosis] = 'ELIX8' then 1 else 0 end) as 	ELIX8
,max(case when [diagnosis] = 'ELIX9' then 1 else 0 end) as 	ELIX9 
into #ElixbyPatient5
  FROM [dbo].[diagnoses] d
  JOIN [dbo].[claims] c on d.claim_id = c.claim_id
  INNER JOIN #patientswith6months b 
  ON c.patient_id = b.patient_id
    WHERE c.formatted_date >= (b.first_service_date + 730) AND c.formatted_date <= (b.first_service_date + 912)
    group by c.patient_id


INSERT INTO Temporal_Data_Patient_Modeling_FINAL (patient_id, ELIX1, ELIX10, ELIX11, ELIX12, ELIX13, ELIX14, ELIX15,
ELIX16, ELIX17, ELIX18, ELIX19, ELIX2, ELIX20, ELIX21, ELIX22, ELIX23, ELIX24, ELIX25, ELIX26, ELIX27, ELIX28, ELIX29,
ELIX3, ELIX4, ELIX5, ELIX6, ELIX7, ELIX8, ELIX9, age, race, sex, total_claims, unique_providers, 
unique_place_service, years_observed, avg_claim_days, max_claim_days, total_diagnoses, unique_diagnoses,
total_procedures, unique_hcpcs, unique_procedure_groups, total_drug_count, 
avg_drug_count, max_drug_count, had_inpatient, timeSeries)
SELECT
    el.patient_id, 
    el.ELIX1, 
    el.ELIX10, 
    el.ELIX11, 
    el.ELIX12, 
    el.ELIX13, 
    el.ELIX14, 
    el.ELIX15,
    el.ELIX16, 
    el.ELIX17, 
    el.ELIX18, 
    el.ELIX19, 
    el.ELIX2, 
    el.ELIX20, 
    el.ELIX21, 
    el.ELIX22, 
    el.ELIX23, 
    el.ELIX24, 
    el.ELIX25, 
    el.ELIX26, 
    el.ELIX27, 
    el.ELIX28, 
    el.ELIX29,
    el.ELIX3, 
    el.ELIX4, 
    el.ELIX5, 
    el.ELIX6, 
    el.ELIX7, 
    el.ELIX8, 
    el.ELIX9,
    m.age,
    m.race,
    m.sex,
    cf.total_claims,
    cf.unique_providers,
    cf.unique_place_service,
    cf.years_observed,
    cf.avg_claim_days,
    cf.max_claim_days,
    df.total_diagnoses,
    df.unique_diagnoses,
    pf.total_procedures,
    pf.unique_hcpcs,
    pf.unique_procedure_groups,
    dr.total_drug_count,
    dr.avg_drug_count,
    dr.max_drug_count,
    o.had_inpatient,
    'TimeSeries5'
FROM #patientOutcomes5 o
LEFT JOIN #claim_features5 cf
    ON o.patient_id = cf.patient_id
LEFT JOIN #member_features5 m
    ON o.patient_id = m.patient_id
LEFT JOIN #diagnosis_features5 df
    ON o.patient_id = df.patient_id
LEFT JOIN #procedure_features5 pf
    ON o.patient_id = pf.patient_id
LEFT JOIN #drug_features5 dr
    ON o.patient_id = dr.patient_id
LEFT JOIN #ElixbyPatient5 el
    ON o.patient_id = el.patient_id;

/*
THIS IS TIME SERIES NUMBER SIX - COVERING > 912 days 

*/

drop table if exists #patientOutcomes6
SELECT 
    a.patient_id,
    MAX(CASE 
            WHEN a.los IS NOT NULL 
                    AND LTRIM(RTRIM(los)) <> '' 
            THEN 1 ELSE 0 
        END) AS had_inpatient
    into #patientOutcomes6
    FROM dbo.claims a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date >= (b.first_service_date + 912)  
    GROUP BY a.patient_id


drop table if exists #claim_features6

SELECT
        a.patient_id,
        COUNT(*) AS total_claims,
        COUNT(DISTINCT a.provider) AS unique_providers,
        COUNT(DISTINCT a.plcsrvc) AS unique_place_service,
        COUNT(DISTINCT a.year) AS years_observed,
        AVG(CAST(a.claim_days AS FLOAT)) AS avg_claim_days,
        MAX(a.claim_days) AS max_claim_days
    INTO #claim_features6
    FROM dbo.claims a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date >= (b.first_service_date + 912)
    GROUP BY a.patient_id

drop table if exists #member_features6 

    SELECT
        a.patient_id,
        MAX(CASE 
                WHEN a.age = '90+' THEN 90
                ELSE TRY_CONVERT(INT, age)
            END) AS age,
        MAX(a.race) AS race,
        MAX(a.sex) AS sex
    into #member_features6
    FROM dbo.members a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    GROUP BY a.patient_id


drop table if exists #diagnosis_features6 

    SELECT
        c.patient_id,
        COUNT(*) AS total_diagnoses,
        COUNT(DISTINCT d.diagnosis) AS unique_diagnoses
    INTO #diagnosis_features6
    FROM dbo.claims c
    LEFT JOIN dbo.diagnoses d
        ON c.claim_id = d.claim_id
     INNER JOIN #patientswith6months b 
    ON c.patient_id = b.patient_id
    WHERE c.formatted_date >= (b.first_service_date + 912) 
    GROUP BY c.patient_id

drop table if exists #procedure_features6 

    SELECT
        c.patient_id,
        COUNT(*) AS total_procedures,
        COUNT(DISTINCT p.hcpcs) AS unique_hcpcs,
        COUNT(DISTINCT p.hcpcs_grp) AS unique_procedure_groups
    INTO #procedure_features6
    FROM dbo.claims c
    LEFT JOIN dbo.procedures p
        ON c.claim_id = p.claim_id
    INNER JOIN #patientswith6months b 
    ON c.patient_id = b.patient_id
    WHERE c.formatted_date >= (b.first_service_date + 912)
    GROUP BY c.patient_id

drop table if exists #drug_features6 

    SELECT
        a.patient_id,
        SUM(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END) AS total_drug_count,
        AVG(CAST(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END AS FLOAT)) AS avg_drug_count,
        MAX(CASE 
                WHEN a.drug_count LIKE '%+' THEN 7
                ELSE TRY_CONVERT(INT, a.drug_count)
            END) AS max_drug_count
    INTO #drug_features6
    FROM #drugCountWithDates a
    INNER JOIN #patientswith6months b 
    ON a.patient_id = b.patient_id
    WHERE a.formatted_date >= (b.first_service_date + 912) 
    GROUP BY a.patient_id

    /* Here I am creating a table that has the elix codes */
drop table if exists #ElixbyPatient6

SELECT c.patient_id
,max(case when [diagnosis] = 'ELIX1' then 1 else 0 end) as 	ELIX1
,max(case when [diagnosis] = 'ELIX10' then 1 else 0 end) as 	ELIX10
,max(case when [diagnosis] = 'ELIX11' then 1 else 0 end) as 	ELIX11
,max(case when [diagnosis] = 'ELIX12' then 1 else 0 end) as 	ELIX12
,max(case when [diagnosis] = 'ELIX13' then 1 else 0 end) as 	ELIX13
,max(case when [diagnosis] = 'ELIX14' then 1 else 0 end) as 	ELIX14
,max(case when [diagnosis] = 'ELIX15' then 1 else 0 end) as 	ELIX15
,max(case when [diagnosis] = 'ELIX16' then 1 else 0 end) as 	ELIX16
,max(case when [diagnosis] = 'ELIX17' then 1 else 0 end) as 	ELIX17
,max(case when [diagnosis] = 'ELIX18' then 1 else 0 end) as 	ELIX18
,max(case when [diagnosis] = 'ELIX19' then 1 else 0 end) as 	ELIX19
,max(case when [diagnosis] = 'ELIX2' then 1 else 0 end) as 	ELIX2
,max(case when [diagnosis] = 'ELIX20' then 1 else 0 end) as 	ELIX20
,max(case when [diagnosis] = 'ELIX21' then 1 else 0 end) as 	ELIX21
,max(case when [diagnosis] = 'ELIX22' then 1 else 0 end) as 	ELIX22
,max(case when [diagnosis] = 'ELIX23' then 1 else 0 end) as 	ELIX23
,max(case when [diagnosis] = 'ELIX24' then 1 else 0 end) as 	ELIX24
,max(case when [diagnosis] = 'ELIX25' then 1 else 0 end) as 	ELIX25
,max(case when [diagnosis] = 'ELIX26' then 1 else 0 end) as 	ELIX26
,max(case when [diagnosis] = 'ELIX27' then 1 else 0 end) as 	ELIX27
,max(case when [diagnosis] = 'ELIX28' then 1 else 0 end) as 	ELIX28
,max(case when [diagnosis] = 'ELIX29' then 1 else 0 end) as 	ELIX29
,max(case when [diagnosis] = 'ELIX3' then 1 else 0 end) as 	ELIX3
,max(case when [diagnosis] = 'ELIX4' then 1 else 0 end) as 	ELIX4
,max(case when [diagnosis] = 'ELIX5' then 1 else 0 end) as 	ELIX5
,max(case when [diagnosis] = 'ELIX6' then 1 else 0 end) as 	ELIX6
,max(case when [diagnosis] = 'ELIX7' then 1 else 0 end) as 	ELIX7
,max(case when [diagnosis] = 'ELIX8' then 1 else 0 end) as 	ELIX8
,max(case when [diagnosis] = 'ELIX9' then 1 else 0 end) as 	ELIX9 
into #ElixbyPatient6
  FROM [dbo].[diagnoses] d
  JOIN [dbo].[claims] c on d.claim_id = c.claim_id
  INNER JOIN #patientswith6months b 
  ON c.patient_id = b.patient_id
    WHERE c.formatted_date >= (b.first_service_date + 912) 
    group by c.patient_id


INSERT INTO Temporal_Data_Patient_Modeling_FINAL (patient_id, ELIX1, ELIX10, ELIX11, ELIX12, ELIX13, ELIX14, ELIX15,
ELIX16, ELIX17, ELIX18, ELIX19, ELIX2, ELIX20, ELIX21, ELIX22, ELIX23, ELIX24, ELIX25, ELIX26, ELIX27, ELIX28, ELIX29,
ELIX3, ELIX4, ELIX5, ELIX6, ELIX7, ELIX8, ELIX9, age, race, sex, total_claims, unique_providers, 
unique_place_service, years_observed, avg_claim_days, max_claim_days, total_diagnoses, unique_diagnoses,
total_procedures, unique_hcpcs, unique_procedure_groups, total_drug_count, 
avg_drug_count, max_drug_count, had_inpatient, timeSeries)
SELECT
    el.patient_id, 
    el.ELIX1, 
    el.ELIX10, 
    el.ELIX11, 
    el.ELIX12, 
    el.ELIX13, 
    el.ELIX14, 
    el.ELIX15,
    el.ELIX16, 
    el.ELIX17, 
    el.ELIX18, 
    el.ELIX19, 
    el.ELIX2, 
    el.ELIX20, 
    el.ELIX21, 
    el.ELIX22, 
    el.ELIX23, 
    el.ELIX24, 
    el.ELIX25, 
    el.ELIX26, 
    el.ELIX27, 
    el.ELIX28, 
    el.ELIX29,
    el.ELIX3, 
    el.ELIX4, 
    el.ELIX5, 
    el.ELIX6, 
    el.ELIX7, 
    el.ELIX8, 
    el.ELIX9,
    m.age,
    m.race,
    m.sex,
    cf.total_claims,
    cf.unique_providers,
    cf.unique_place_service,
    cf.years_observed,
    cf.avg_claim_days,
    cf.max_claim_days,
    df.total_diagnoses,
    df.unique_diagnoses,
    pf.total_procedures,
    pf.unique_hcpcs,
    pf.unique_procedure_groups,
    dr.total_drug_count,
    dr.avg_drug_count,
    dr.max_drug_count,
    o.had_inpatient,
    'TimeSeries6'
FROM #patientOutcomes6 o
LEFT JOIN #claim_features6 cf
    ON o.patient_id = cf.patient_id
LEFT JOIN #member_features6 m
    ON o.patient_id = m.patient_id
LEFT JOIN #diagnosis_features6 df
    ON o.patient_id = df.patient_id
LEFT JOIN #procedure_features6 pf
    ON o.patient_id = pf.patient_id
LEFT JOIN #drug_features6 dr
    ON o.patient_id = dr.patient_id
LEFT JOIN #ElixbyPatient6 el
    ON o.patient_id = el.patient_id;


-- below are queries to check my work and to check the number of null drug data.

    select distinct(timeSeries), count(*) as records from [dbo].[Temporal_Data_Patient_Modeling_FINAL]
     WHERE total_drug_count IS null
     GROUP BY timeSeries
    ORDER BY timeSeries
   
    select distinct(timeSeries), count(*) as records from [dbo].[Temporal_Data_Patient_Modeling_FINAL]
      GROUP BY timeSeries
    ORDER BY timeSeries

--removing nulls and setting them to 0   
   UPDATE DBO.[Temporal_Data_Patient_Modeling_FINAL] SET total_drug_count = 0
        WHERE total_drug_count IS null

   UPDATE DBO.[Temporal_Data_Patient_Modeling_FINAL] SET avg_drug_count = 0
        WHERE avg_drug_count IS null

    UPDATE DBO.[Temporal_Data_Patient_Modeling_FINAL] SET max_drug_count = 0
        WHERE max_drug_count IS null

--verifying the final table
    select top 1000 * from [dbo].[Temporal_Data_Patient_Modeling_FINAL]

    select max(avg_claim_days) as Most_Days, min(avg_claim_days) as Fewest_Days from [dbo].[Temporal_Data_Patient_Modeling_FINAL]


    select * from [dbo].[Temporal_Data_Patient_Modeling_FINAL]