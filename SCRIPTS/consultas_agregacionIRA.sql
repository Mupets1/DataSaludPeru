SET STATISTICS TIME ON;

SELECT
    u.departamento,
    i.ano,
    SUM(i.ira_no_neumonia) AS total_ira
FROM salud.IRA_Hechos AS i
INNER JOIN dw.DimUbigeo AS u
    ON i.ubigeo = u.Ubigeo
GROUP BY
    u.departamento,
    i.ano
ORDER BY
    u.departamento,
    i.ano;

SET STATISTICS TIME OFF;