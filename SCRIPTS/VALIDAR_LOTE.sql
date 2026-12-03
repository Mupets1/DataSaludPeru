USE DataSaludPeru;
GO

DECLARE @validasIRA BIGINT, @revisionIRA BIGINT;
DECLARE @validasEDA BIGINT, @revisionEDA BIGINT;

EXEC stg.usp_Validar_Lote
    @dataset = 'IRA',
    @lote_id = 26,
    @filas_validas = @validasIRA OUTPUT,
    @filas_revision = @revisionIRA OUTPUT;

EXEC stg.usp_Validar_Lote
    @dataset = 'EDA',
    @lote_id = 27,
    @filas_validas = @validasEDA OUTPUT,
    @filas_revision = @revisionEDA OUTPUT;

SELECT
    'IRA' AS Dataset,
    @validasIRA AS Filas_validas,
    @revisionIRA AS Filas_revision
UNION ALL
SELECT
    'EDA',
    @validasEDA,
    @revisionEDA;