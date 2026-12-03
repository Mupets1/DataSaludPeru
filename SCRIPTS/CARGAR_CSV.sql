USE DataSaludPeru;
GO
DROP TABLE IF EXISTS #IRA;
DROP TABLE IF EXISTS #EDA;
SET NOCOUNT ON;

-- Evitar duplicar una carga anterior
IF EXISTS (SELECT 1 FROM stg.IRA_Staging)
   OR EXISTS (SELECT 1 FROM stg.EDA_Staging)
BEGIN
    THROW 50001, 'Las tablas staging ya contienen datos. No se repetira la carga.', 1;
END;

-- Tabla temporal para recibir IRA
CREATE TABLE #IRA (
    departamento NVARCHAR(100),
    provincia NVARCHAR(100),
    distrito NVARCHAR(100),
    ano INT,
    semana INT,
    sub_reg_nt VARCHAR(10),
    ubigeo VARCHAR(20),
    ira_no_neumonia INT,
    neumonias_men5 INT,
    neumonias_60mas INT,
    hospitalizados_men5 INT,
    hospitalizados_60mas INT,
    defunciones_men5 INT,
    defunciones_60mas INT
);

-- Tabla temporal para recibir EDA
CREATE TABLE #EDA (
    departamento NVARCHAR(100),
    provincia NVARCHAR(100),
    distrito NVARCHAR(100),
    ano INT,
    semana INT,
    sub_reg_nt VARCHAR(10),
    ubigeo VARCHAR(20),
    episodios_men5 INT,
    hospitalizados_men5 INT,
    defunciones_men5 INT,
    episodios_may5 INT,
    hospitalizados_may5 INT,
    defunciones_may5 INT
);

-- Cargar IRA (separador punto y coma)
BULK INSERT #IRA
FROM 'C:\Users\user\Desktop\EVALUACION FINAL\DATASETS\datos_abiertos_vigilancia_iras_2000_2025.csv'
WITH (
    FORMAT = 'CSV',
    FIELDTERMINATOR = ';',
    FIRSTROW = 2,
    CODEPAGE = '65001',
    ROWTERMINATOR = '0x0a',
    TABLOCK,
    BATCHSIZE = 100000
);

-- Cargar EDA (separador coma)
BULK INSERT #EDA
FROM 'C:\Users\user\Desktop\EVALUACION FINAL\DATASETS\datos_abiertos_vigilancia_edas_2000_2025.csv'
WITH (
    FORMAT = 'CSV',
    FIELDTERMINATOR = ',',
    FIRSTROW = 2,
    CODEPAGE = '65001',
    ROWTERMINATOR = '0x0a',
    TABLOCK,
    BATCHSIZE = 100000
);

-- Insertar en las tablas staging existentes
INSERT INTO stg.IRA_Staging (
    departamento, provincia, distrito, ano, semana,
    sub_reg_nt, ubigeo, ira_no_neumonia, neumonias_men5,
    neumonias_60mas, hospitalizados_men5, hospitalizados_60mas,
    defunciones_men5, defunciones_60mas
)
SELECT
    departamento, provincia, distrito, ano, semana,
    sub_reg_nt, ubigeo, ira_no_neumonia, neumonias_men5,
    neumonias_60mas, hospitalizados_men5, hospitalizados_60mas,
    defunciones_men5, defunciones_60mas
FROM #IRA;

INSERT INTO stg.EDA_Staging (
    departamento, provincia, distrito, ano, semana,
    sub_reg_nt, ubigeo, episodios_men5, hospitalizados_men5,
    defunciones_men5, episodios_may5, hospitalizados_may5,
    defunciones_may5
)
SELECT
    departamento, provincia, distrito, ano, semana,
    sub_reg_nt, ubigeo, episodios_men5, hospitalizados_men5,
    defunciones_men5, episodios_may5, hospitalizados_may5,
    defunciones_may5
FROM #EDA;

-- Verificar cantidades cargadas
SELECT
    'IRA' AS Dataset,
    COUNT_BIG(*) AS Registros
FROM stg.IRA_Staging
UNION ALL
SELECT
    'EDA',
    COUNT_BIG(*)
FROM stg.EDA_Staging;
GO