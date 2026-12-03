SELECT
    TABLE_SCHEMA,
    TABLE_NAME
FROM INFORMATION_SCHEMA.TABLES
WHERE TABLE_TYPE = 'BASE TABLE'
ORDER BY TABLE_SCHEMA, TABLE_NAME;


IF NOT EXISTS (
    SELECT 1
    FROM sys.schemas
    WHERE name = 'dw'
)
BEGIN
    EXEC('CREATE SCHEMA dw');
END;
GO

SELECT name
FROM sys.schemas
WHERE name = 'dw';

CREATE TABLE dw.DimUbigeo (
    UbigeoKey INT IDENTITY(1,1) PRIMARY KEY,
    Ubigeo CHAR(6) NOT NULL UNIQUE,
    Departamento VARCHAR(50) NOT NULL,
    Provincia VARCHAR(50) NOT NULL,
    Distrito VARCHAR(50) NOT NULL
);
GO
SELECT *
FROM dw.DimUbigeo;
EXEC sp_help 'salud.IRA_Hechos';
EXEC sp_help 'salud.EDA_Hechos';


SELECT
    TABLE_NAME,
    COLUMN_NAME,
    DATA_TYPE,
    CHARACTER_MAXIMUM_LENGTH
FROM INFORMATION_SCHEMA.COLUMNS
WHERE TABLE_SCHEMA = 'salud'
  AND TABLE_NAME IN ('IRA_Hechos', 'EDA_Hechos')
ORDER BY TABLE_NAME, ORDINAL_POSITION;

INSERT INTO dw.DimUbigeo (
    Ubigeo,
    Departamento,
    Provincia,
    Distrito
)
SELECT DISTINCT
    ubigeo,
    departamento,
    provincia,
    distrito
FROM (
    SELECT ubigeo, departamento, provincia, distrito
    FROM salud.IRA_Hechos

    UNION

    SELECT ubigeo, departamento, provincia, distrito
    FROM salud.EDA_Hechos
) AS Ubicaciones;
GO

SELECT COUNT(*) AS TotalUbigeos
FROM dw.DimUbigeo;

CREATE TABLE dw.DimPeriodoEpidemiologico (
    PeriodoKey INT IDENTITY(1,1) PRIMARY KEY,
    Ano INT NOT NULL,
    Semana INT NOT NULL,
    CONSTRAINT UQ_DimPeriodo UNIQUE (Ano, Semana)
);
GO

INSERT INTO dw.DimPeriodoEpidemiologico (Ano, Semana)
SELECT DISTINCT Ano, Semana
FROM (
    SELECT ano AS Ano, semana AS Semana
    FROM salud.IRA_Hechos

    UNION

    SELECT ano AS Ano, semana AS Semana
    FROM salud.EDA_Hechos
) AS Periodos;
GO

SELECT COUNT(*) AS TotalPeriodos
FROM dw.DimPeriodoEpidemiologico;

CREATE TABLE dw.FactIRA (
    FactIRAKey BIGINT IDENTITY(1,1) PRIMARY KEY,
    UbigeoKey INT NOT NULL,
    PeriodoKey INT NOT NULL,
    SubRegNT VARCHAR(10) NOT NULL,
    IraNoNeumonia INT NOT NULL,
    NeumoniasMen5 INT NOT NULL,
    Neumonias60Mas INT NOT NULL,
    HospitalizadosMen5 INT NOT NULL,
    Hospitalizados60Mas INT NOT NULL,
    DefuncionesMen5 INT NOT NULL,
    Defunciones60Mas INT NOT NULL,

    CONSTRAINT FK_FactIRA_Ubigeo
        FOREIGN KEY (UbigeoKey)
        REFERENCES dw.DimUbigeo(UbigeoKey),

    CONSTRAINT FK_FactIRA_Periodo
        FOREIGN KEY (PeriodoKey)
        REFERENCES dw.DimPeriodoEpidemiologico(PeriodoKey)
);
GO

INSERT INTO dw.FactIRA (
    UbigeoKey,
    PeriodoKey,
    SubRegNT,
    IraNoNeumonia,
    NeumoniasMen5,
    Neumonias60Mas,
    HospitalizadosMen5,
    Hospitalizados60Mas,
    DefuncionesMen5,
    Defunciones60Mas
)
SELECT
    U.UbigeoKey,
    P.PeriodoKey,
    I.sub_reg_nt,
    I.ira_no_neumonia,
    I.neumonias_men5,
    I.neumonias_60mas,
    I.hospitalizados_men5,
    I.hospitalizados_60mas,
    I.defunciones_men5,
    I.defunciones_60mas
FROM salud.IRA_Hechos I
INNER JOIN dw.DimUbigeo U
    ON I.ubigeo = U.Ubigeo
INNER JOIN dw.DimPeriodoEpidemiologico P
    ON I.ano = P.Ano
   AND I.semana = P.Semana;
GO

SELECT COUNT(*) AS TotalFactIRA
FROM dw.FactIRA;

CREATE TABLE dw.FactEDA (
    FactEDAKey BIGINT IDENTITY(1,1) PRIMARY KEY,
    UbigeoKey INT NOT NULL,
    PeriodoKey INT NOT NULL,
    SubRegNT VARCHAR(10) NOT NULL,
    EpisodiosMen5 INT NOT NULL,
    HospitalizadosMen5 INT NOT NULL,
    DefuncionesMen5 INT NOT NULL,
    EpisodiosMay5 INT NOT NULL,
    HospitalizadosMay5 INT NOT NULL,
    DefuncionesMay5 INT NOT NULL,

    CONSTRAINT FK_FactEDA_Ubigeo
        FOREIGN KEY (UbigeoKey)
        REFERENCES dw.DimUbigeo(UbigeoKey),

    CONSTRAINT FK_FactEDA_Periodo
        FOREIGN KEY (PeriodoKey)
        REFERENCES dw.DimPeriodoEpidemiologico(PeriodoKey)
);
GO

INSERT INTO dw.FactEDA (
    UbigeoKey,
    PeriodoKey,
    SubRegNT,
    EpisodiosMen5,
    HospitalizadosMen5,
    DefuncionesMen5,
    EpisodiosMay5,
    HospitalizadosMay5,
    DefuncionesMay5
)
SELECT
    U.UbigeoKey,
    P.PeriodoKey,
    E.sub_reg_nt,
    E.episodios_men5,
    E.hospitalizados_men5,
    E.defunciones_men5,
    E.episodios_may5,
    E.hospitalizados_may5,
    E.defunciones_may5
FROM salud.EDA_Hechos E
INNER JOIN dw.DimUbigeo U
    ON E.ubigeo = U.Ubigeo
INNER JOIN dw.DimPeriodoEpidemiologico P
    ON E.ano = P.Ano
   AND E.semana = P.Semana;
GO

SELECT COUNT(*) AS TotalFactEDA
FROM dw.FactEDA;

SELECT 'IRA original' AS Tabla, COUNT_BIG(*) AS Registros
FROM salud.IRA_Hechos

UNION ALL

SELECT 'IRA DW', COUNT_BIG(*)
FROM dw.FactIRA

UNION ALL

SELECT 'EDA original', COUNT_BIG(*)
FROM salud.EDA_Hechos

UNION ALL

SELECT 'EDA DW', COUNT_BIG(*)
FROM dw.FactEDA;

CREATE INDEX IX_FactIRA_Ubigeo_Periodo
ON dw.FactIRA (UbigeoKey, PeriodoKey);
GO

CREATE INDEX IX_FactEDA_Ubigeo_Periodo
ON dw.FactEDA (UbigeoKey, PeriodoKey);
GO

SELECT
    U.Departamento,
    P.Ano,
    SUM(F.IraNoNeumonia) AS TotalIraNoNeumonia,
    SUM(F.NeumoniasMen5) AS TotalNeumoniasMen5,
    SUM(F.Neumonias60Mas) AS TotalNeumonias60Mas
FROM dw.FactIRA F
INNER JOIN dw.DimUbigeo U
    ON F.UbigeoKey = U.UbigeoKey
INNER JOIN dw.DimPeriodoEpidemiologico P
    ON F.PeriodoKey = P.PeriodoKey
GROUP BY U.Departamento, P.Ano
ORDER BY P.Ano, U.Departamento;

SELECT
    U.Departamento,
    P.Ano,
    SUM(F.EpisodiosMen5) AS EpisodiosMen5,
    SUM(F.HospitalizadosMen5) AS HospitalizadosMen5,
    SUM(F.DefuncionesMen5) AS DefuncionesMen5,
    SUM(F.EpisodiosMay5) AS EpisodiosMay5,
    SUM(F.HospitalizadosMay5) AS HospitalizadosMay5,
    SUM(F.DefuncionesMay5) AS DefuncionesMay5
FROM dw.FactEDA F
INNER JOIN dw.DimUbigeo U
    ON F.UbigeoKey = U.UbigeoKey
INNER JOIN dw.DimPeriodoEpidemiologico P
    ON F.PeriodoKey = P.PeriodoKey
GROUP BY U.Departamento, P.Ano
ORDER BY P.Ano, U.Departamento;