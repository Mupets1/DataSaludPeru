USE DataSaludPeru;
GO

DECLARE @cargadasIRA BIGINT, @cargadasEDA BIGINT;

EXEC salud.usp_Ingestar_Lote
    @dataset = 'IRA',
    @lote_id = 26,
    @tamano_bloque = 100000,
    @validar = 0,
    @filas_cargadas = @cargadasIRA OUTPUT;

EXEC salud.usp_Ingestar_Lote
    @dataset = 'EDA',
    @lote_id = 27,
    @tamano_bloque = 100000,
    @validar = 0,
    @filas_cargadas = @cargadasEDA OUTPUT;

SELECT
    @cargadasIRA AS IRA_Cargadas,
    @cargadasEDA AS EDA_Cargadas;