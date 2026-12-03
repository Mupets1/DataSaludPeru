USE DataSaludPeru;
GO

DECLARE @loteIRA INT, @loteEDA INT;

EXEC aud.usp_Crear_Lote
    @dataset = 'IRA',
    @origen = N'datos_abiertos_vigilancia_iras_2000_2025.csv',
    @lote_id = @loteIRA OUTPUT;

EXEC aud.usp_Crear_Lote
    @dataset = 'EDA',
    @origen = N'datos_abiertos_vigilancia_edas_2000_2025.csv',
    @lote_id = @loteEDA OUTPUT;

UPDATE stg.IRA_Staging
SET lote_id = @loteIRA;

UPDATE stg.EDA_Staging
SET lote_id = @loteEDA;

SELECT @loteIRA AS Lote_IRA, @loteEDA AS Lote_EDA;