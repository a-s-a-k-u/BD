-- генерируем ровно 12 последних полных календарных месяцев и перемножаем с ведомствами
WITH Месяцы AS (
    SELECT
        generate_series(
            DATE_TRUNC('month', CURRENT_DATE) - INTERVAL '12 months',
            DATE_TRUNC('month', CURRENT_DATE) - INTERVAL '1 month',
            INTERVAL '1 month'
        )::date	AS Отчетный_месяц
)
SELECT
    в.id	AS Ведомство_id,
    в.Наименование	AS "Ведомство",
    TO_CHAR(м.Отчетный_месяц, 'YYYY-MM')	AS "Отчетный месяц"
FROM Ведомство в
CROSS JOIN Месяцы м
ORDER BY в.Наименование, м.Отчетный_месяц;

-- считаем завершенные, просроченные и среднюю длительность по месяцу именно ЗАВЕРШЕНИЯ
WITH Финиш_заявлений AS (
    SELECT
        Заявление_id,
        MIN(Дата_и_время_события)	AS Дата_завершения
    FROM Событие_статуса
    WHERE Статус_в IN ('Одобрено', 'Отказано')
    GROUP BY Заявление_id
)
SELECT
    в.Наименование	AS "Ведомство",
    DATE_TRUNC('month', ф.Дата_завершения)::date	AS "Месяц завершения",
    COUNT(з.id)	AS "Завершено",
    SUM(
        CASE
            WHEN ф.Дата_завершения > з.Дата_и_время_подачи + (р.Срок_оказания_дней * INTERVAL '1 day')
            THEN 1 ELSE 0
        END
    )	AS "Просроченных завершений",
    ROUND(
        AVG(EXTRACT(EPOCH FROM (ф.Дата_завершения - з.Дата_и_время_подачи)) / 86400.0)::numeric,
        2
    )	AS "Средняя длительность (дней)"
FROM Финиш_заявлений ф
JOIN Заявление з	ON з.id = ф.Заявление_id
JOIN Регламент р	ON р.id = з.Регламент_id
JOIN Услуга у	ON у.id = р.Услуга_id
JOIN Ведомство в	ON в.id = у.Ведомство_id
WHERE ф.Дата_завершения >= DATE_TRUNC('month', CURRENT_DATE) - INTERVAL '12 months'
  AND ф.Дата_завершения < DATE_TRUNC('month', CURRENT_DATE)
GROUP BY в.id, в.Наименование, DATE_TRUNC('month', ф.Дата_завершения)::date
ORDER BY в.Наименование, "Месяц завершения";

-- Запрос 3. Одна строка — одно ведомство за один полный календарный месяц.
-- Подача, фактическое завершение и наступление просрочки могут попасть в разные месяцы.
WITH Месяцы AS (
    SELECT generate_series(
        date_trunc('month', CURRENT_DATE) - INTERVAL '12 months',
        date_trunc('month', CURRENT_DATE) - INTERVAL '1 month',
        INTERVAL '1 month'
    )::date AS Месяц
), Финиш AS (
    SELECT Заявление_id, MIN(Дата_и_время_события) AS Завершено
    FROM Событие_статуса
    WHERE Статус_в IN ('Одобрено', 'Отказано')
    GROUP BY Заявление_id
), Даты AS (
    SELECT у.Ведомство_id, з.Дата_и_время_подачи AS Подано, ф.Завершено,
           з.Дата_и_время_подачи + р.Срок_оказания_дней * INTERVAL '1 day' AS Дедлайн
    FROM Заявление з
    JOIN Регламент р ON р.id = з.Регламент_id
    JOIN Услуга у ON у.id = р.Услуга_id
    LEFT JOIN Финиш ф ON ф.Заявление_id = з.id
), Подачи AS (
    SELECT Ведомство_id, date_trunc('month', Подано)::date AS Месяц, COUNT(*) AS Подано
    FROM Даты GROUP BY Ведомство_id, date_trunc('month', Подано)::date
), Завершения AS (
    SELECT Ведомство_id, date_trunc('month', Завершено)::date AS Месяц, COUNT(*) AS Завершено,
           SUM(CASE WHEN Завершено > Дедлайн THEN 1 ELSE 0 END) AS Закрыто_поздно,
           ROUND(AVG(EXTRACT(EPOCH FROM (Завершено - Подано)) / 86400.0)::numeric, 2) AS Среднее_дней
    FROM Даты WHERE Завершено IS NOT NULL
    GROUP BY Ведомство_id, date_trunc('month', Завершено)::date
), Начало_просрочки AS (
    -- Считаем заявление один раз, в месяце дедлайна. Финиш точно в дедлайн считается своевременным.
    SELECT Ведомство_id, date_trunc('month', Дедлайн)::date AS Месяц, COUNT(*) AS Стало_просрочено
    FROM Даты WHERE COALESCE(Завершено, CURRENT_TIMESTAMP) > Дедлайн
    GROUP BY Ведомство_id, date_trunc('month', Дедлайн)::date
), Сводка AS (
    SELECT в.id AS Ведомство_id, в.Наименование, м.Месяц,
           COALESCE(п.Подано, 0) AS Подано, COALESCE(з.Завершено, 0) AS Завершено,
           COALESCE(з.Закрыто_поздно, 0) AS Закрыто_поздно,
           COALESCE(н.Стало_просрочено, 0) AS Стало_просрочено, з.Среднее_дней
    FROM Ведомство в CROSS JOIN Месяцы м
    LEFT JOIN Подачи п ON п.Ведомство_id = в.id AND п.Месяц = м.Месяц
    LEFT JOIN Завершения з ON з.Ведомство_id = в.id AND з.Месяц = м.Месяц
    LEFT JOIN Начало_просрочки н ON н.Ведомство_id = в.id AND н.Месяц = м.Месяц
)
SELECT Наименование AS "Ведомство", to_char(Месяц, 'YYYY-MM') AS "Месяц",
       Подано AS "Подано", Завершено AS "Завершено",
       Завершено - Закрыто_поздно AS "Завершено в срок", Закрыто_поздно AS "Завершено с опозданием",
       Стало_просрочено AS "Впервые просрочено", Среднее_дней AS "Средняя длительность (дней)",
       SUM(Подано) OVER итог AS "Накопительно подано",
       SUM(Завершено) OVER итог AS "Накопительно завершено",
       SUM(Закрыто_поздно) OVER итог AS "Накопительно закрыто поздно",
       SUM(Стало_просрочено) OVER итог AS "Накопительно впервые просрочено",
       ROUND(AVG(Подано) OVER три, 2) AS "Скользящее ср. новых (3 мес.)",
       ROUND(AVG(Завершено) OVER три, 2) AS "Скользящее ср. завершенных (3 мес.)"
FROM Сводка
-- Окно начинается заново для каждого ведомства. Итог копит с начала отчёта, «три» берёт до трёх строк.
WINDOW итог AS (PARTITION BY Ведомство_id ORDER BY Месяц ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW),
       три AS (PARTITION BY Ведомство_id ORDER BY Месяц ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)
ORDER BY Наименование, Месяц;
