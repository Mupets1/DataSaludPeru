/* =============================================================================
   04_Triggers.sql
   Proyecto : DataSalud Peru - CIIN1021P
   Requiere : 01 (tablas), 02 (funciones) y 03 (procedimientos) ejecutados.
   Re-ejecutable: SI (CREATE OR ALTER).

   Triggers (todos AFTER, a nivel de SENTENCIA, y escritos para MULTIPLES FILAS:
   usan las pseudotablas inserted / deleted como conjuntos; nunca asumen 1 fila):
     salud.trg_IRA_Hechos_Auditoria  / salud.trg_EDA_Hechos_Auditoria   INSERT, UPDATE, DELETE
     salud.trg_IRA_Hechos_Integridad / salud.trg_EDA_Hechos_Integridad  INSERT, UPDATE

   Como distingue la operacion el trigger de auditoria:
     solo inserted con filas        -> INSERT
     inserted y deleted con filas   -> UPDATE
     solo deleted con filas         -> DELETE
   Una sola sentencia INSERT ... SELECT sobre FULL OUTER JOIN (inserted, deleted) por PK
   registra todas las filas afectadas, sin cursores ni fila a fila.

   Modo "ingesta por bloques": si salud.usp_Ingestar_Lote fijo SESSION_CONTEXT('ingesta_lote'),
   los INSERT se registran como UN resumen por sentencia (filas_afectadas = tamano del bloque)
   para no generar millones de filas JSON en la carga masiva. UPDATE y DELETE siempre se
   auditan fila por fila. Nota de seguridad: en la fase de roles se restringira quien puede
   ejecutar la ingesta; el resumen tambien queda auditado (usuario, fecha, lote, filas).

   Atomicidad: el trigger se ejecuta dentro de la transaccion de la sentencia. Si la
   auditoria falla, la sentencia completa falla (no hay cambios sin rastro). Si la transaccion
   se revierte, las filas de auditoria de esa transaccion tambien se revierten.
   ============================================================================= */
USE DataSaludPeru;
GO

/* -----------------------------------------------------------------------------
   salud.trg_IRA_Hechos_Auditoria
   Registra en aud.Auditoria_DML: objeto, operacion, fecha/hora, usuario, id de la fila,
   lote y JSON de valores anteriores/nuevos.
   ----------------------------------------------------------------------------- */
CREATE OR ALTER TRIGGER salud.trg_IRA_Hechos_Auditoria
ON salud.IRA_Hechos
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM inserted) AND NOT EXISTS (SELECT 1 FROM deleted)
        RETURN;                                   -- la sentencia no afecto filas

    DECLARE @lote_ingesta INT = TRY_CONVERT(INT, SESSION_CONTEXT(N'ingesta_lote'));

    IF @lote_ingesta IS NOT NULL AND NOT EXISTS (SELECT 1 FROM deleted)
    BEGIN
        -- Resumen de ingesta por bloques (solo INSERT)
        INSERT aud.Auditoria_DML (objeto_afectado, tipo_operacion, id_registro, filas_afectadas, lote_id, valores_anteriores, valores_nuevos)
        SELECT N'salud.IRA_Hechos', 'INSERT', NULL, COUNT(*), @lote_ingesta, NULL,
               CONCAT(N'{"modo":"ingesta_por_bloque","lote_id":', @lote_ingesta, N',"filas":', COUNT(*), N'}')
        FROM inserted;
        RETURN;
    END

    -- Auditoria fila por fila (INSERT / UPDATE / DELETE manuales o de cualquier otro origen)
    INSERT aud.Auditoria_DML (objeto_afectado, tipo_operacion, id_registro, filas_afectadas, lote_id, valores_anteriores, valores_nuevos)
    SELECT N'salud.IRA_Hechos',
           CASE WHEN i.ira_id IS NOT NULL AND d.ira_id IS NOT NULL THEN 'UPDATE'
                WHEN i.ira_id IS NOT NULL THEN 'INSERT'
                ELSE 'DELETE' END,
           COALESCE(i.ira_id, d.ira_id),
           1,
           COALESCE(i.lote_id, d.lote_id),
           CASE WHEN d.ira_id IS NOT NULL THEN
                (SELECT d.ira_id AS ira_id, d.ubigeo AS ubigeo, d.ano AS ano, d.semana AS semana, d.sub_reg_nt AS sub_reg_nt,
                        d.departamento AS departamento, d.provincia AS provincia, d.distrito AS distrito,
                        d.ira_no_neumonia AS ira_no_neumonia, d.neumonias_men5 AS neumonias_men5, d.neumonias_60mas AS neumonias_60mas,
                        d.hospitalizados_men5 AS hospitalizados_men5, d.hospitalizados_60mas AS hospitalizados_60mas,
                        d.defunciones_men5 AS defunciones_men5, d.defunciones_60mas AS defunciones_60mas, d.lote_id AS lote_id
                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES) END,
           CASE WHEN i.ira_id IS NOT NULL THEN
                (SELECT i.ira_id AS ira_id, i.ubigeo AS ubigeo, i.ano AS ano, i.semana AS semana, i.sub_reg_nt AS sub_reg_nt,
                        i.departamento AS departamento, i.provincia AS provincia, i.distrito AS distrito,
                        i.ira_no_neumonia AS ira_no_neumonia, i.neumonias_men5 AS neumonias_men5, i.neumonias_60mas AS neumonias_60mas,
                        i.hospitalizados_men5 AS hospitalizados_men5, i.hospitalizados_60mas AS hospitalizados_60mas,
                        i.defunciones_men5 AS defunciones_men5, i.defunciones_60mas AS defunciones_60mas, i.lote_id AS lote_id
                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES) END
    FROM inserted AS i
    FULL OUTER JOIN deleted AS d ON d.ira_id = i.ira_id;
END;
GO

/* -----------------------------------------------------------------------------
   salud.trg_EDA_Hechos_Auditoria  (misma logica para salud.EDA_Hechos)
   ----------------------------------------------------------------------------- */
CREATE OR ALTER TRIGGER salud.trg_EDA_Hechos_Auditoria
ON salud.EDA_Hechos
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM inserted) AND NOT EXISTS (SELECT 1 FROM deleted)
        RETURN;

    DECLARE @lote_ingesta INT = TRY_CONVERT(INT, SESSION_CONTEXT(N'ingesta_lote'));

    IF @lote_ingesta IS NOT NULL AND NOT EXISTS (SELECT 1 FROM deleted)
    BEGIN
        INSERT aud.Auditoria_DML (objeto_afectado, tipo_operacion, id_registro, filas_afectadas, lote_id, valores_anteriores, valores_nuevos)
        SELECT N'salud.EDA_Hechos', 'INSERT', NULL, COUNT(*), @lote_ingesta, NULL,
               CONCAT(N'{"modo":"ingesta_por_bloque","lote_id":', @lote_ingesta, N',"filas":', COUNT(*), N'}')
        FROM inserted;
        RETURN;
    END

    INSERT aud.Auditoria_DML (objeto_afectado, tipo_operacion, id_registro, filas_afectadas, lote_id, valores_anteriores, valores_nuevos)
    SELECT N'salud.EDA_Hechos',
           CASE WHEN i.eda_id IS NOT NULL AND d.eda_id IS NOT NULL THEN 'UPDATE'
                WHEN i.eda_id IS NOT NULL THEN 'INSERT'
                ELSE 'DELETE' END,
           COALESCE(i.eda_id, d.eda_id),
           1,
           COALESCE(i.lote_id, d.lote_id),
           CASE WHEN d.eda_id IS NOT NULL THEN
                (SELECT d.eda_id AS eda_id, d.ubigeo AS ubigeo, d.ano AS ano, d.semana AS semana, d.sub_reg_nt AS sub_reg_nt,
                        d.departamento AS departamento, d.provincia AS provincia, d.distrito AS distrito,
                        d.episodios_men5 AS episodios_men5, d.hospitalizados_men5 AS hospitalizados_men5, d.defunciones_men5 AS defunciones_men5,
                        d.episodios_may5 AS episodios_may5, d.hospitalizados_may5 AS hospitalizados_may5, d.defunciones_may5 AS defunciones_may5,
                        d.lote_id AS lote_id
                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES) END,
           CASE WHEN i.eda_id IS NOT NULL THEN
                (SELECT i.eda_id AS eda_id, i.ubigeo AS ubigeo, i.ano AS ano, i.semana AS semana, i.sub_reg_nt AS sub_reg_nt,
                        i.departamento AS departamento, i.provincia AS provincia, i.distrito AS distrito,
                        i.episodios_men5 AS episodios_men5, i.hospitalizados_men5 AS hospitalizados_men5, i.defunciones_men5 AS defunciones_men5,
                        i.episodios_may5 AS episodios_may5, i.hospitalizados_may5 AS hospitalizados_may5, i.defunciones_may5 AS defunciones_may5,
                        i.lote_id AS lote_id
                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES) END
    FROM inserted AS i
    FULL OUTER JOIN deleted AS d ON d.eda_id = i.eda_id;
END;
GO

/* -----------------------------------------------------------------------------
   salud.trg_IRA_Hechos_Integridad
   Regla de calidad (ultima barrera aunque alguien inserte sin pasar por el SP):
     - semana entre 1 y 53           (salud.fn_SemanaEpidemiologicaValida)
     - ubigeo de exactamente 6 digitos (salud.fn_UbigeoValido)
     - ano entre 2000 y el ano actual
     - sub_reg_nt no vacio (parte de la clave)
   Las medidas negativas y los duplicados de clave ya los bloquean el CHECK y el UNIQUE
   (restricciones declarativas: son mas baratas y claras que un trigger).
   Funcionamiento: cuenta las filas infractoras de TODO el conjunto inserted; si hay alguna,
   revierte la transaccion y lanza el error 51001 con el detalle y un ejemplo.
   IMPORTANTE: un ROLLBACK dentro de un trigger revierte la transaccion COMPLETA (tambien los
   savepoints del llamador); el llamador debe tratar el error 51001 como fin de su transaccion.
   ----------------------------------------------------------------------------- */
CREATE OR ALTER TRIGGER salud.trg_IRA_Hechos_Integridad
ON salud.IRA_Hechos
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM inserted) RETURN;
    IF NOT (UPDATE(ubigeo) OR UPDATE(ano) OR UPDATE(semana) OR UPDATE(sub_reg_nt)) RETURN;   -- en INSERT UPDATE() es TRUE

    DECLARE @n_semana INT, @n_ubigeo INT, @n_ano INT, @n_subreg INT, @ejemplo NVARCHAR(300);

    SELECT @n_semana = SUM(CASE WHEN salud.fn_SemanaEpidemiologicaValida(i.semana) = 0 THEN 1 ELSE 0 END),
           @n_ubigeo = SUM(CASE WHEN salud.fn_UbigeoValido(i.ubigeo) = 0 THEN 1 ELSE 0 END),
           @n_ano    = SUM(CASE WHEN i.ano < 2000 OR i.ano > YEAR(SYSDATETIME()) THEN 1 ELSE 0 END),
           @n_subreg = SUM(CASE WHEN LTRIM(RTRIM(i.sub_reg_nt)) = '' THEN 1 ELSE 0 END)
    FROM inserted AS i;

    IF @n_semana + @n_ubigeo + @n_ano + @n_subreg > 0
    BEGIN
        SELECT TOP (1) @ejemplo = CONCAT(N'ubigeo=', i.ubigeo, N', ano=', i.ano, N', semana=', i.semana, N', sub_reg_nt=', i.sub_reg_nt)
        FROM inserted AS i
        WHERE salud.fn_SemanaEpidemiologicaValida(i.semana) = 0
           OR salud.fn_UbigeoValido(i.ubigeo) = 0
           OR i.ano < 2000 OR i.ano > YEAR(SYSDATETIME())
           OR LTRIM(RTRIM(i.sub_reg_nt)) = '';

        DECLARE @msg NVARCHAR(2048) = CONCAT(
            N'Integridad violada en salud.IRA_Hechos. Filas con semana fuera de 1-53: ', @n_semana,
            N'; ubigeo invalido: ', @n_ubigeo, N'; ano fuera de rango: ', @n_ano,
            N'; sub_reg_nt vacio: ', @n_subreg, N'. Ejemplo: ', @ejemplo);

        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW 51001, @msg, 1;
    END
END;
GO

/* -----------------------------------------------------------------------------
   salud.trg_EDA_Hechos_Integridad  (misma regla; error 51002)
   ----------------------------------------------------------------------------- */
CREATE OR ALTER TRIGGER salud.trg_EDA_Hechos_Integridad
ON salud.EDA_Hechos
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM inserted) RETURN;
    IF NOT (UPDATE(ubigeo) OR UPDATE(ano) OR UPDATE(semana) OR UPDATE(sub_reg_nt)) RETURN;

    DECLARE @n_semana INT, @n_ubigeo INT, @n_ano INT, @n_subreg INT, @ejemplo NVARCHAR(300);

    SELECT @n_semana = SUM(CASE WHEN salud.fn_SemanaEpidemiologicaValida(i.semana) = 0 THEN 1 ELSE 0 END),
           @n_ubigeo = SUM(CASE WHEN salud.fn_UbigeoValido(i.ubigeo) = 0 THEN 1 ELSE 0 END),
           @n_ano    = SUM(CASE WHEN i.ano < 2000 OR i.ano > YEAR(SYSDATETIME()) THEN 1 ELSE 0 END),
           @n_subreg = SUM(CASE WHEN LTRIM(RTRIM(i.sub_reg_nt)) = '' THEN 1 ELSE 0 END)
    FROM inserted AS i;

    IF @n_semana + @n_ubigeo + @n_ano + @n_subreg > 0
    BEGIN
        SELECT TOP (1) @ejemplo = CONCAT(N'ubigeo=', i.ubigeo, N', ano=', i.ano, N', semana=', i.semana, N', sub_reg_nt=', i.sub_reg_nt)
        FROM inserted AS i
        WHERE salud.fn_SemanaEpidemiologicaValida(i.semana) = 0
           OR salud.fn_UbigeoValido(i.ubigeo) = 0
           OR i.ano < 2000 OR i.ano > YEAR(SYSDATETIME())
           OR LTRIM(RTRIM(i.sub_reg_nt)) = '';

        DECLARE @msg NVARCHAR(2048) = CONCAT(
            N'Integridad violada en salud.EDA_Hechos. Filas con semana fuera de 1-53: ', @n_semana,
            N'; ubigeo invalido: ', @n_ubigeo, N'; ano fuera de rango: ', @n_ano,
            N'; sub_reg_nt vacio: ', @n_subreg, N'. Ejemplo: ', @ejemplo);

        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW 51002, @msg, 1;
    END
END;
GO

/* -----------------------------------------------------------------------------
   VERIFICACION: deben existir 4 triggers habilitados (is_disabled = 0)
   ----------------------------------------------------------------------------- */
SELECT OBJECT_SCHEMA_NAME(t.parent_id) + N'.' + OBJECT_NAME(t.parent_id) AS tabla,
       t.name AS trigger_nombre, t.is_disabled, t.modify_date
FROM sys.triggers AS t
WHERE t.parent_class_desc = N'OBJECT_OR_COLUMN'
  AND OBJECT_SCHEMA_NAME(t.parent_id) = N'salud'
ORDER BY tabla, t.name;
GO
