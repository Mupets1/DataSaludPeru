SET STATISTICS TIME ON;

SELECT
    u.Departamento,
    p.Ano,
    SUM(e.EpisodiosMen5) AS Total_EDA
FROM dw.FactEDA AS e
INNER JOIN dw.DimUbigeo AS u
    ON e.UbigeoKey = u.UbigeoKey
INNER JOIN dw.DimPeriodoEpidemiologico AS p
    ON e.PeriodoKey = p.PeriodoKey
GROUP BY
    u.Departamento,
    p.Ano
ORDER BY
    u.Departamento,
    p.Ano;

SET STATISTICS TIME OFF;