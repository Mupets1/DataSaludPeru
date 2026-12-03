/* =============================================================================
   05_Pruebas.sql
   Proyecto : DataSalud Peru - CIIN1021P
   Requiere : scripts 01 a 04 ejecutados.
   Ejecutar : TODO el archivo de una sola vez (F5) en SSMS. Es UN SOLO LOTE (sin GO).

   DATOS DE DEMOSTRACION, NO REALES
   - Todo el trabajo se hace con lotes marcados es_demo = 1 y claves con sub_reg_nt = 'DM'.
   - Al inicio y al final se eliminan SOLO los datos de lotes es_demo = 1.
   - aud.Auditoria_DML y aud.Log_Errores se conservan como evidencia (son el log de pruebas).
   - Con @limpiar_al_final = 0 se conservan tambien los datos demo para inspeccionarlos.

   Resultado: una tabla con cada comprobacion (esperado vs obtenido -> OK / FALLO) y
   consultas de evidencia (auditoria, cuarentena, log de errores).
   ============================================================================= */
USE DataSaludPeru;
SET NOCOUNT ON;
SET XACT_ABORT OFF;      -- requerido para probar SAVEPOINT (con ON la transaccion quedaria condenada)

DECLARE @limpiar_al_final BIT = 1;
DECLARE @tx_actual INT;
IF OBJECT_ID(N'tempdb..#Resultados') IS NOT NULL DROP TABLE #Resultados;
CREATE TABLE #Resultados
(
    n           INT IDENTITY(1,1) PRIMARY KEY,
    prueba      VARCHAR(12)   NOT NULL,
    descripcion NVARCHAR(200) NOT NULL,
    esperado    NVARCHAR(100) NOT NULL,
    obtenido    NVARCHAR(100) NULL,
    resultado AS CASE WHEN obtenido = esperado THEN 'OK' ELSE 'FALLO' END
);

DECLARE @lote_a INT, @lote_b INT, @lote_c INT, @lote_d INT, @lote_e INT,
        @cargadas BIGINT, @v BIGINT, @r BIGINT,
        @n BIGINT, @x BIGINT, @aud0 BIGINT, @aud1 BIGINT,
        @err INT, @estado_tx INT;

/* ---------------------------------------------------------------------------
   0. LIMPIEZA de corridas anteriores (solo lotes demo)
   --------------------------------------------------------------------------- */
DELETE h FROM salud.IRA_Hechos AS h JOIN aud.Lote_Carga AS l ON l.lote_id = h.lote_id WHERE l.es_demo = 1;
DELETE h FROM salud.EDA_Hechos AS h JOIN aud.Lote_Carga AS l ON l.lote_id = h.lote_id WHERE l.es_demo = 1;
DELETE s FROM stg.IRA_Staging  AS s JOIN aud.Lote_Carga AS l ON l.lote_id = s.lote_id WHERE l.es_demo = 1;
DELETE s FROM stg.EDA_Staging  AS s JOIN aud.Lote_Carga AS l ON l.lote_id = s.lote_id WHERE l.es_demo = 1;
DELETE c FROM stg.Registros_Cuarentena AS c JOIN aud.Lote_Carga AS l ON l.lote_id = c.lote_id WHERE l.es_demo = 1;
DELETE FROM aud.Lote_Carga WHERE es_demo = 1;

SELECT @aud0 = ISNULL(MAX(auditoria_id), 0) FROM aud.Auditoria_DML;   -- linea base de auditoria

/* ---------------------------------------------------------------------------
   1. DATOS DEMO - LOTE A (IRA): 3 validos + 6 con problemas
      fila 1  valida
      fila 2  valida
      fila 3  valida
      fila 4  semana 0                      -> SEMANA_FUERA_RANGO
      fila 5  ira_no_neumonia = -4          -> VALOR_NEGATIVO
      fila 6  ubigeo '15010' (5 digitos)    -> UBIGEO_INVALIDO
      filas 7 y 8  misma clave              -> DUPLICADO_EN_LOTE (ambas)
      fila 9  semana 54 y ubigeo 'ABC123'   -> 2 motivos
   --------------------------------------------------------------------------- */
EXEC aud.usp_Crear_Lote @dataset = 'IRA', @origen = N'DEMO 05_Pruebas lote A', @es_demo = 1, @lote_id = @lote_a OUTPUT;

INSERT stg.IRA_Staging (departamento, provincia, distrito, ano, semana, sub_reg_nt, ubigeo,
                        ira_no_neumonia, neumonias_men5, neumonias_60mas, hospitalizados_men5,
                        hospitalizados_60mas, defunciones_men5, defunciones_60mas, lote_id)
VALUES ('LIMA',  'LIMA', 'LIMA',       2025, 10, 'DM', '150101',  5, 1, 0, 0, 0, 0, 0, @lote_a),
       ('LIMA',  'LIMA', 'LIMA',       2025, 11, 'DM', '150101',  7, 0, 1, 0, 0, 0, 0, @lote_a),
       ('CUSCO', 'ANTA', 'HUAROCONDO', 2025, 10, 'DM', '080305',  3, 0, 0, 0, 0, 0, 0, @lote_a),
       ('LIMA',  'LIMA', 'ANCON',      2025,  0, 'DM', '150102',  1, 0, 0, 0, 0, 0, 0, @lote_a),
       ('LIMA',  'LIMA', 'ATE',        2025, 12, 'DM', '150103', -4, 0, 0, 0, 0, 0, 0, @lote_a),
       ('LIMA',  'LIMA', 'BARRANCO',   2025, 13, 'DM', '15010',   2, 0, 0, 0, 0, 0, 0, @lote_a),
       ('LIMA',  'LIMA', 'BRENA',      2025, 14, 'DM', '150104',  2, 0, 0, 0, 0, 0, 0, @lote_a),
       ('LIMA',  'LIMA', 'BRENA',      2025, 14, 'DM', '150104',  9, 0, 0, 0, 0, 0, 0, @lote_a),
       ('LIMA',  'LIMA', 'CALLAO',     2025, 54, 'DM', 'ABC123',  1, 0, 0, 0, 0, 0, 0, @lote_a);

/* ---------------------------------------------------------------------------
   PRUEBAS 01 a 04: ingesta (valida + carga por bloques de 2 filas) y validacion
   --------------------------------------------------------------------------- */
EXEC salud.usp_Ingestar_Lote @dataset = 'IRA', @lote_id = @lote_a, @tamano_bloque = 2, @validar = 1,
                             @filas_cargadas = @cargadas OUTPUT;

-- T01 Insercion de registros validos
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T01', N'Filas cargadas por el SP de ingesta (lote A)', '3', CONVERT(NVARCHAR(100), @cargadas));

SELECT @n = COUNT(*) FROM salud.IRA_Hechos WHERE lote_id = @lote_a;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T01', N'Filas en salud.IRA_Hechos del lote A', '3', CONVERT(NVARCHAR(100), @n));

SELECT @n = COUNT(*) FROM stg.IRA_Staging WHERE lote_id = @lote_a AND estado_validacion = 'CARGADO';
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T01', N'Filas de staging marcadas CARGADO', '3', CONVERT(NVARCHAR(100), @n));

SELECT @n = COUNT(*) FROM stg.IRA_Staging WHERE lote_id = @lote_a AND estado_validacion = 'REVISION';
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T01', N'Filas de staging marcadas REVISION', '6', CONVERT(NVARCHAR(100), @n));

-- T02 Semana invalida: cuarentena, conservada en staging sin modificar y ausente de la definitiva
SELECT @n = COUNT(*) FROM stg.Registros_Cuarentena
WHERE lote_id = @lote_a AND dataset = 'IRA' AND codigo_motivo = 'SEMANA_FUERA_RANGO';
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T02', N'Motivos SEMANA_FUERA_RANGO (semana 0 y semana 54)', '2', CONVERT(NVARCHAR(100), @n));

SELECT @n = COUNT(*) FROM stg.IRA_Staging WHERE lote_id = @lote_a AND semana = 0 AND estado_validacion = 'REVISION';
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T02', N'La fila con semana 0 se conserva en staging, sin corregir, en REVISION', '1', CONVERT(NVARCHAR(100), @n));

SELECT @n = COUNT(*) FROM salud.IRA_Hechos WHERE lote_id = @lote_a AND semana NOT BETWEEN 1 AND 53;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T02', N'Ninguna fila con semana invalida llego a la tabla definitiva', '0', CONVERT(NVARCHAR(100), @n));

-- T03 Valores negativos
SELECT @n = COUNT(*) FROM stg.Registros_Cuarentena WHERE lote_id = @lote_a AND codigo_motivo = 'VALOR_NEGATIVO';
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T03', N'Motivos VALOR_NEGATIVO registrados', '1', CONVERT(NVARCHAR(100), @n));

SELECT @n = COUNT(*) FROM stg.IRA_Staging WHERE lote_id = @lote_a AND ira_no_neumonia = -4 AND estado_validacion = 'REVISION';
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T03', N'El valor negativo original (-4) se conserva en staging sin modificar', '1', CONVERT(NVARCHAR(100), @n));

SELECT @n = COUNT(*) FROM salud.IRA_Hechos WHERE ira_no_neumonia < 0;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T03', N'Ningun valor negativo en la tabla definitiva', '0', CONVERT(NVARCHAR(100), @n));

-- T04 Duplicados dentro del lote, ubigeo invalido y motivos multiples
SELECT @n = COUNT(*) FROM stg.Registros_Cuarentena WHERE lote_id = @lote_a AND codigo_motivo = 'DUPLICADO_EN_LOTE';
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T04', N'Filas marcadas DUPLICADO_EN_LOTE (ambas del grupo)', '2', CONVERT(NVARCHAR(100), @n));

SELECT @n = COUNT(*) FROM stg.Registros_Cuarentena WHERE lote_id = @lote_a AND codigo_motivo = 'UBIGEO_INVALIDO';
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T04', N'Motivos UBIGEO_INVALIDO (ubigeo de 5 digitos y ubigeo ABC123)', '2', CONVERT(NVARCHAR(100), @n));

SELECT @n = COUNT(*) FROM (SELECT stg_id FROM stg.Registros_Cuarentena WHERE lote_id = @lote_a
                           GROUP BY stg_id HAVING COUNT(*) = 2) AS q;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T04', N'Filas con dos motivos simultaneos (semana 54 + ubigeo ABC123)', '1', CONVERT(NVARCHAR(100), @n));

-- T04b Duplicado contra la tabla definitiva: lote B repite la clave de la fila 1 del lote A
EXEC aud.usp_Crear_Lote @dataset = 'IRA', @origen = N'DEMO 05_Pruebas lote B', @es_demo = 1, @lote_id = @lote_b OUTPUT;
INSERT stg.IRA_Staging (departamento, provincia, distrito, ano, semana, sub_reg_nt, ubigeo,
                        ira_no_neumonia, neumonias_men5, neumonias_60mas, hospitalizados_men5,
                        hospitalizados_60mas, defunciones_men5, defunciones_60mas, lote_id)
VALUES ('LIMA', 'LIMA', 'LIMA',  2025, 10, 'DM', '150101', 5, 1, 0, 0, 0, 0, 0, @lote_b),   -- clave ya cargada
       ('LIMA', 'LIMA', 'LINCE', 2025, 15, 'DM', '150105', 4, 0, 0, 0, 0, 0, 0, @lote_b);   -- nueva, valida

EXEC stg.usp_Validar_Lote @dataset = 'IRA', @lote_id = @lote_b, @filas_validas = @v OUTPUT, @filas_revision = @r OUTPUT;

SELECT @n = COUNT(*) FROM stg.Registros_Cuarentena WHERE lote_id = @lote_b AND codigo_motivo = 'DUPLICADO_EN_DEFINITIVA';
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T04', N'DUPLICADO_EN_DEFINITIVA detectado (lote B contra lote A ya cargado)', '1', CONVERT(NVARCHAR(100), @n));
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T04', N'Lote B: filas validas / en revision', '1/1', CONCAT(@v, '/', @r));

/* ---------------------------------------------------------------------------
   PRUEBA 05: auditoria INSERT / UPDATE / DELETE (incluye operaciones de varias filas)
   --------------------------------------------------------------------------- */
-- T05a Resumen de la ingesta por bloques (2 bloques: 2 + 1 filas) -> 2 filas de resumen, 3 filas en total
SELECT @n = COUNT(*) FROM aud.Auditoria_DML
WHERE auditoria_id > @aud0 AND lote_id = @lote_a AND objeto_afectado = N'salud.IRA_Hechos'
  AND tipo_operacion = 'INSERT' AND id_registro IS NULL;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T05', N'Auditoria: resumenes de ingesta por bloque (lote A)', '2', CONVERT(NVARCHAR(100), @n));

SELECT @n = ISNULL(SUM(filas_afectadas), 0) FROM aud.Auditoria_DML
WHERE auditoria_id > @aud0 AND lote_id = @lote_a AND objeto_afectado = N'salud.IRA_Hechos'
  AND tipo_operacion = 'INSERT' AND id_registro IS NULL;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T05', N'Auditoria: suma de filas_afectadas de los resumenes', '3', CONVERT(NVARCHAR(100), @n));

-- T05b INSERT manual de una fila (auditoria fila por fila)
SELECT @aud1 = ISNULL(MAX(auditoria_id), 0) FROM aud.Auditoria_DML;

INSERT salud.IRA_Hechos (ubigeo, ano, semana, sub_reg_nt, departamento, provincia, distrito,
                         ira_no_neumonia, neumonias_men5, neumonias_60mas, hospitalizados_men5,
                         hospitalizados_60mas, defunciones_men5, defunciones_60mas, lote_id)
VALUES ('150199', 2025, 20, 'DM', 'LIMA', 'LIMA', 'LIMA', 9, 0, 0, 0, 0, 0, 0, @lote_a);
SET @x = SCOPE_IDENTITY();

SELECT @n = COUNT(*) FROM aud.Auditoria_DML
WHERE auditoria_id > @aud1 AND tipo_operacion = 'INSERT' AND id_registro = @x
  AND objeto_afectado = N'salud.IRA_Hechos' AND valores_anteriores IS NULL AND valores_nuevos IS NOT NULL;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T05', N'Auditoria: INSERT manual registrado con valores nuevos', '1', CONVERT(NVARCHAR(100), @n));

-- T05c UPDATE de una fila: valores anteriores y nuevos distintos
SELECT @aud1 = ISNULL(MAX(auditoria_id), 0) FROM aud.Auditoria_DML;
UPDATE salud.IRA_Hechos SET ira_no_neumonia = ira_no_neumonia + 100 WHERE ira_id = @x;

SELECT @n = COUNT(*) FROM aud.Auditoria_DML
WHERE auditoria_id > @aud1 AND tipo_operacion = 'UPDATE' AND id_registro = @x
  AND valores_anteriores IS NOT NULL AND valores_nuevos IS NOT NULL AND valores_anteriores <> valores_nuevos;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T05', N'Auditoria: UPDATE de 1 fila con valores anteriores y nuevos', '1', CONVERT(NVARCHAR(100), @n));

-- T05d UPDATE de VARIAS filas en una sola sentencia (3 cargadas + 1 manual = 4)
SELECT @aud1 = ISNULL(MAX(auditoria_id), 0) FROM aud.Auditoria_DML;
UPDATE salud.IRA_Hechos SET provincia = N'PROV DEMO' WHERE lote_id = @lote_a;

SELECT @n = COUNT(DISTINCT id_registro) FROM aud.Auditoria_DML
WHERE auditoria_id > @aud1 AND tipo_operacion = 'UPDATE' AND objeto_afectado = N'salud.IRA_Hechos';
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T05', N'Auditoria: UPDATE multifila (4 filas -> 4 registros de auditoria)', '4', CONVERT(NVARCHAR(100), @n));

-- T05e DELETE de VARIAS filas en una sola sentencia (la manual + la de semana 11 del lote A)
SELECT @aud1 = ISNULL(MAX(auditoria_id), 0) FROM aud.Auditoria_DML;
DELETE FROM salud.IRA_Hechos WHERE ira_id = @x OR (lote_id = @lote_a AND semana = 11);

SELECT @n = COUNT(*) FROM aud.Auditoria_DML
WHERE auditoria_id > @aud1 AND tipo_operacion = 'DELETE' AND objeto_afectado = N'salud.IRA_Hechos'
  AND valores_anteriores IS NOT NULL AND valores_nuevos IS NULL;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T05', N'Auditoria: DELETE multifila (2 filas -> 2 registros con valores anteriores)', '2', CONVERT(NVARCHAR(100), @n));

SELECT @n = COUNT(*) FROM aud.Auditoria_DML
WHERE auditoria_id > @aud0 AND usuario_sql = SUSER_SNAME() AND fecha_hora IS NOT NULL;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T05', N'Auditoria: todas las filas tienen usuario y fecha (conteo > 0 -> SI)', 'SI',
        CASE WHEN @n > 0 THEN 'SI' ELSE 'NO' END);

/* ---------------------------------------------------------------------------
   PRUEBA 06: trigger de integridad (multifila, INSERT y UPDATE)
   --------------------------------------------------------------------------- */
   
-- T06a INSERT de 2 filas, una valida y una con semana 0: debe fallar TODA la sentencia
SET @err = NULL;
BEGIN TRY
    INSERT salud.IRA_Hechos (ubigeo, ano, semana, sub_reg_nt, departamento, provincia, distrito,
                             ira_no_neumonia, neumonias_men5, neumonias_60mas, hospitalizados_men5,
                             hospitalizados_60mas, defunciones_men5, defunciones_60mas, lote_id)
    VALUES ('150198', 2025, 21, 'DM', 'LIMA', 'LIMA', 'LIMA', 1, 0, 0, 0, 0, 0, 0, @lote_a),   -- valida
           ('150197', 2025,  0, 'DM', 'LIMA', 'LIMA', 'LIMA', 1, 0, 0, 0, 0, 0, 0, @lote_a);   -- semana 0
END TRY
BEGIN CATCH
    SET @err = ERROR_NUMBER();
END CATCH;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T06', N'Trigger IRA bloquea INSERT con semana 0 (error 51001)', '51001', CONVERT(NVARCHAR(100), @err));

SELECT @n = COUNT(*) FROM salud.IRA_Hechos WHERE sub_reg_nt = 'DM' AND ubigeo IN ('150198', '150197');
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T06', N'La sentencia multifila se revirtio completa (ni la fila valida quedo)', '0', CONVERT(NVARCHAR(100), @n));

SET @tx_actual = @@TRANCOUNT;

INSERT #Resultados
    (Prueba, Descripcion, Esperado, Obtenido)
VALUES
    ('T06', N'No queda transaccion abierta tras el rechazo (@@TRANCOUNT)',
     '0', CONVERT(NVARCHAR(100), @tx_actual));



-- T06b UPDATE que deja la semana en 99: debe rechazarse y conservar el valor original
SET @err = NULL;
BEGIN TRY
    UPDATE salud.IRA_Hechos SET semana = 99 WHERE lote_id = @lote_a AND ubigeo = '150101' AND semana = 10;
END TRY
BEGIN CATCH
    SET @err = ERROR_NUMBER();
END CATCH;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T06', N'Trigger IRA bloquea UPDATE con semana 99 (error 51001)', '51001', CONVERT(NVARCHAR(100), @err));

SELECT @n = COUNT(*) FROM salud.IRA_Hechos WHERE lote_id = @lote_a AND ubigeo = '150101' AND semana = 10;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T06', N'La fila conserva su semana original (10)', '1', CONVERT(NVARCHAR(100), @n));

/* ---------------------------------------------------------------------------
   Bloque EDA (lote E): mismo flujo para comprobar los objetos de EDA
      2 validas, 1 con semana 54, 1 con valor negativo
   --------------------------------------------------------------------------- */
EXEC aud.usp_Crear_Lote @dataset = 'EDA', @origen = N'DEMO 05_Pruebas lote E', @es_demo = 1, @lote_id = @lote_e OUTPUT;
INSERT stg.EDA_Staging (departamento, provincia, distrito, ano, semana, sub_reg_nt, ubigeo,
                        episodios_men5, hospitalizados_men5, defunciones_men5,
                        episodios_may5, hospitalizados_may5, defunciones_may5, lote_id)
VALUES ('AMAZONAS', 'CHACHAPOYAS', 'CHACHAPOYAS', 2025,  5, 'DM', '010101', 2, 0, 0, 1, 0, 0, @lote_e),
       ('AMAZONAS', 'CHACHAPOYAS', 'CHACHAPOYAS', 2025,  6, 'DM', '010101', 4, 0, 0, 6, 0, 0, @lote_e),
       ('AMAZONAS', 'CHACHAPOYAS', 'ASUNCION',    2025, 54, 'DM', '010102', 1, 0, 0, 1, 0, 0, @lote_e),
       ('AMAZONAS', 'CHACHAPOYAS', 'BALSAS',      2025,  7, 'DM', '010103', -1, 0, 0, 1, 0, 0, @lote_e);

EXEC salud.usp_Ingestar_Lote @dataset = 'EDA', @lote_id = @lote_e, @tamano_bloque = 10, @validar = 1,
                             @filas_cargadas = @cargadas OUTPUT;

INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T01-EDA', N'EDA: filas cargadas (2 validas)', '2', CONVERT(NVARCHAR(100), @cargadas));

SELECT @n = COUNT(*) FROM stg.Registros_Cuarentena WHERE lote_id = @lote_e AND dataset = 'EDA';
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T02-EDA', N'EDA: motivos en cuarentena (semana 54 + negativo)', '2', CONVERT(NVARCHAR(100), @n));

SELECT @aud1 = ISNULL(MAX(auditoria_id), 0) FROM aud.Auditoria_DML;
UPDATE salud.EDA_Hechos SET episodios_men5 = episodios_men5 + 1 WHERE lote_id = @lote_e;
SELECT @n = COUNT(*) FROM aud.Auditoria_DML
WHERE auditoria_id > @aud1 AND tipo_operacion = 'UPDATE' AND objeto_afectado = N'salud.EDA_Hechos';
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T05-EDA', N'EDA: UPDATE multifila auditado (2 filas)', '2', CONVERT(NVARCHAR(100), @n));

SET @err = NULL;
BEGIN TRY
    INSERT salud.EDA_Hechos (ubigeo, ano, semana, sub_reg_nt, departamento, provincia, distrito,
                             episodios_men5, hospitalizados_men5, defunciones_men5,
                             episodios_may5, hospitalizados_may5, defunciones_may5, lote_id)
    VALUES ('010199', 2025, 54, 'DM', 'AMAZONAS', 'CHACHAPOYAS', 'X', 1, 0, 0, 1, 0, 0, @lote_e);
END TRY
BEGIN CATCH
    SET @err = ERROR_NUMBER();
END CATCH;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T06-EDA', N'Trigger EDA bloquea INSERT con semana 54 (error 51002)', '51002', CONVERT(NVARCHAR(100), @err));

/* ---------------------------------------------------------------------------
   PRUEBA 07: funciones
   --------------------------------------------------------------------------- */
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T07', N'fn_UbigeoValido: 150101 / 15010 / 15A101 / NULL / 010101',
        '1,0,0,0,1',
        CONCAT(salud.fn_UbigeoValido('150101'), ',', salud.fn_UbigeoValido('15010'), ',',
               salud.fn_UbigeoValido('15A101'), ',', salud.fn_UbigeoValido(NULL), ',',
               salud.fn_UbigeoValido('010101')));

INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T07', N'fn_SemanaEpidemiologicaValida: 0 / 1 / 53 / 54 / NULL',
        '0,1,1,0,0',
        CONCAT(salud.fn_SemanaEpidemiologicaValida(0), ',', salud.fn_SemanaEpidemiologicaValida(1), ',',
               salud.fn_SemanaEpidemiologicaValida(53), ',', salud.fn_SemanaEpidemiologicaValida(54), ',',
               salud.fn_SemanaEpidemiologicaValida(NULL)));

INSERT #Resultados (prueba, descripcion, esperado, obtenido)
SELECT 'T07', N'fn_UbigeoDescomponer(150101): departamento / provincia / distrito',
       '15/1501/150101', CONCAT(u.cod_departamento, '/', u.cod_provincia, '/', u.cod_distrito)
FROM salud.fn_UbigeoDescomponer('150101') AS u;

INSERT #Resultados (prueba, descripcion, esperado, obtenido)
SELECT 'T07', N'fn_UbigeoDescomponer(15010): invalido -> codigos NULL', 'NULL',
       COALESCE(CONVERT(VARCHAR(10), u.cod_departamento), 'NULL')
FROM salud.fn_UbigeoDescomponer('15010') AS u;

/* ---------------------------------------------------------------------------
   PRUEBA 08: TRY/CATCH + ROLLBACK (sin transaccion externa)
   Lote C: 3 filas validas, bloques de 2, error simulado en el bloque 2.
   Esperado: el bloque 1 queda confirmado (2 filas), el bloque 2 se revierte,
   el error se registra, el lote queda en ERROR y NO queda transaccion abierta.
   Luego se re-ejecuta SIN error y se carga la fila que faltaba (idempotencia).
   --------------------------------------------------------------------------- */
   
EXEC aud.usp_Crear_Lote @dataset = 'IRA', @origen = N'DEMO 05_Pruebas lote C', @es_demo = 1, @lote_id = @lote_c OUTPUT;
INSERT stg.IRA_Staging (departamento, provincia, distrito, ano, semana, sub_reg_nt, ubigeo,
                        ira_no_neumonia, neumonias_men5, neumonias_60mas, hospitalizados_men5,
                        hospitalizados_60mas, defunciones_men5, defunciones_60mas, lote_id)
VALUES ('LIMA', 'LIMA', 'LIMA', 2025, 50, 'DM', '150101', 1, 0, 0, 0, 0, 0, 0, @lote_c),
       ('LIMA', 'LIMA', 'LIMA', 2025, 51, 'DM', '150101', 2, 0, 0, 0, 0, 0, 0, @lote_c),
       ('LIMA', 'LIMA', 'LIMA', 2025, 52, 'DM', '150101', 3, 0, 0, 0, 0, 0, 0, @lote_c);

SET @err = NULL;
BEGIN TRY
    EXEC salud.usp_Ingestar_Lote @dataset = 'IRA', @lote_id = @lote_c, @tamano_bloque = 2, @validar = 1,
                                 @simular_error_en_bloque = 2, @filas_cargadas = @cargadas OUTPUT;
END TRY
BEGIN CATCH
    SET @err = ERROR_NUMBER();
END CATCH;

INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T08', N'El error simulado llega al llamador (THROW)', '50099', CONVERT(NVARCHAR(100), @err));

SELECT @n = COUNT(*) FROM salud.IRA_Hechos WHERE lote_id = @lote_c;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T08', N'Bloque 1 confirmado, bloque 2 revertido (filas en definitiva)', '2', CONVERT(NVARCHAR(100), @n));

SELECT @n = COUNT(*) FROM stg.IRA_Staging WHERE lote_id = @lote_c AND estado_validacion = 'VALIDO';
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T08', N'La fila del bloque revertido sigue en staging como VALIDO', '1', CONVERT(NVARCHAR(100), @n));

SELECT @n = COUNT(*) FROM aud.Log_Errores WHERE lote_id = @lote_c AND numero_error = 50099;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T08', N'Error registrado en aud.Log_Errores', '1', CONVERT(NVARCHAR(100), @n));

INSERT #Resultados (prueba, descripcion, esperado, obtenido)
SELECT 'T08', N'Lote marcado en estado ERROR', 'ERROR', estado FROM aud.Lote_Carga WHERE lote_id = @lote_c;

SET @tx_actual = @@TRANCOUNT;

INSERT #Resultados
    (Prueba, Descripcion, Esperado, Obtenido)
VALUES
    ('T08', N'No queda transaccion abierta tras el rechazo (@@TRANCOUNT)',
     '0', CONVERT(NVARCHAR(100), @tx_actual));

-- Re-ejecucion sin error: continua donde quedo
EXEC salud.usp_Ingestar_Lote @dataset = 'IRA', @lote_id = @lote_c, @tamano_bloque = 2, @validar = 1,
                             @filas_cargadas = @cargadas OUTPUT;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T08', N'Re-ejecucion: carga solo la fila pendiente', '1', CONVERT(NVARCHAR(100), @cargadas));

SELECT @n = COUNT(*) FROM salud.IRA_Hechos WHERE lote_id = @lote_c;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T08', N'Re-ejecucion: total del lote en definitiva (sin duplicar)', '3', CONVERT(NVARCHAR(100), @n));

INSERT #Resultados (prueba, descripcion, esperado, obtenido)
SELECT 'T08', N'Lote en COMPLETADO tras la re-ejecucion', 'COMPLETADO', estado FROM aud.Lote_Carga WHERE lote_id = @lote_c;

/* ---------------------------------------------------------------------------
   PRUEBA 09: SAVEPOINT con transaccion externa
   El llamador abre una transaccion, inserta una fila (trabajo propio) y llama al SP de
   ingesta con error simulado. Como ya hay transaccion, el SP usa SAVE TRANSACTION:
   revierte solo su bloque y la transaccion del llamador sigue viva (XACT_STATE = 1).
   Esperado: la fila del llamador se conserva tras el COMMIT; las filas del SP no.
   --------------------------------------------------------------------------- */
   
EXEC aud.usp_Crear_Lote @dataset = 'IRA', @origen = N'DEMO 05_Pruebas lote D', @es_demo = 1, @lote_id = @lote_d OUTPUT;
INSERT stg.IRA_Staging (departamento, provincia, distrito, ano, semana, sub_reg_nt, ubigeo,
                        ira_no_neumonia, neumonias_men5, neumonias_60mas, hospitalizados_men5,
                        hospitalizados_60mas, defunciones_men5, defunciones_60mas, lote_id)
VALUES ('LIMA', 'LIMA', 'LIMA', 2025, 30, 'DM', '150101', 1, 0, 0, 0, 0, 0, 0, @lote_d),
       ('LIMA', 'LIMA', 'LIMA', 2025, 31, 'DM', '150101', 2, 0, 0, 0, 0, 0, 0, @lote_d),
       ('LIMA', 'LIMA', 'LIMA', 2025, 32, 'DM', '150101', 3, 0, 0, 0, 0, 0, 0, @lote_d);

SET @err = NULL;
SET @estado_tx = NULL;

BEGIN TRANSACTION;                                           -- transaccion del llamador

    INSERT salud.IRA_Hechos (ubigeo, ano, semana, sub_reg_nt, departamento, provincia, distrito,
                             ira_no_neumonia, neumonias_men5, neumonias_60mas, hospitalizados_men5,
                             hospitalizados_60mas, defunciones_men5, defunciones_60mas, lote_id)
    VALUES ('150101', 2025, 40, 'DM', 'LIMA', 'LIMA', 'LIMA', 1, 0, 0, 0, 0, 0, 0, @lote_a);   -- trabajo propio del llamador

    BEGIN TRY
        EXEC salud.usp_Ingestar_Lote @dataset = 'IRA', @lote_id = @lote_d, @tamano_bloque = 2, @validar = 1,
                                     @simular_error_en_bloque = 1, @filas_cargadas = @cargadas OUTPUT;
    END TRY
    BEGIN CATCH
        SET @err = ERROR_NUMBER();
        SET @estado_tx = XACT_STATE();                        -- 1 = la transaccion sigue viva y confirmable
    END CATCH;

    SELECT @n = COUNT(*) FROM salud.IRA_Hechos WHERE lote_id = @lote_a AND ubigeo = '150101' AND semana = 40;
    INSERT #Resultados (prueba, descripcion, esperado, obtenido)
    VALUES ('T09', N'Dentro de la transaccion: la fila del llamador sigue presente', '1', CONVERT(NVARCHAR(100), @n));

    SELECT @n = COUNT(*) FROM salud.IRA_Hechos WHERE lote_id = @lote_d;
    INSERT #Resultados (prueba, descripcion, esperado, obtenido)
    VALUES ('T09', N'Dentro de la transaccion: el bloque del SP se revirtio al savepoint', '0', CONVERT(NVARCHAR(100), @n));

    IF XACT_STATE() = 1
        COMMIT TRANSACTION;
    ELSE IF XACT_STATE() = -1
        ROLLBACK TRANSACTION;

INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T09', N'El error simulado llego al llamador', '50099', CONVERT(NVARCHAR(100), @err));
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T09', N'XACT_STATE() en el CATCH (1 = transaccion viva tras ROLLBACK a savepoint)', '1', CONVERT(NVARCHAR(100), @estado_tx));

SELECT @n = COUNT(*) FROM salud.IRA_Hechos WHERE lote_id = @lote_a AND ubigeo = '150101' AND semana = 40;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T09', N'Tras el COMMIT: la fila del llamador persiste', '1', CONVERT(NVARCHAR(100), @n));

SELECT @n = COUNT(*) FROM salud.IRA_Hechos WHERE lote_id = @lote_d;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T09', N'Tras el COMMIT: las filas del SP no persisten', '0', CONVERT(NVARCHAR(100), @n));

SELECT @n = COUNT(*) FROM aud.Log_Errores WHERE lote_id = @lote_d AND numero_error = 50099;
INSERT #Resultados (prueba, descripcion, esperado, obtenido)
VALUES ('T09', N'El error quedo registrado y confirmado junto con la transaccion del llamador', '1', CONVERT(NVARCHAR(100), @n));

SET @tx_actual = @@TRANCOUNT;

INSERT #Resultados
    (Prueba, Descripcion, Esperado, Obtenido)
VALUES
    ('T09', N'No queda transaccion abierta tras el rechazo (@@TRANCOUNT)',
     '0', CONVERT(NVARCHAR(100), @tx_actual));
/* ---------------------------------------------------------------------------
   RESULTADOS
   --------------------------------------------------------------------------- */
SELECT n, prueba, descripcion, esperado, obtenido, resultado FROM #Resultados ORDER BY n;

SELECT SUM(CASE WHEN resultado = 'OK' THEN 1 ELSE 0 END)    AS pruebas_ok,
       SUM(CASE WHEN resultado = 'FALLO' THEN 1 ELSE 0 END) AS pruebas_fallo,
       COUNT(*)                                             AS total
FROM #Resultados;

/* Evidencia 1: cuarentena del lote A (motivos de rechazo) */
SELECT c.stg_id, c.codigo_motivo, c.detalle_motivo, c.ubigeo, c.ano, c.semana, c.sub_reg_nt, c.estado_revision
FROM stg.Registros_Cuarentena AS c
WHERE c.lote_id = @lote_a
ORDER BY c.stg_id, c.codigo_motivo;

/* Evidencia 2: auditoria generada por esta corrida */
SELECT auditoria_id, objeto_afectado, tipo_operacion, fecha_hora, usuario_sql, id_registro,
       filas_afectadas, lote_id, valores_anteriores, valores_nuevos
FROM aud.Auditoria_DML
WHERE auditoria_id > @aud0
ORDER BY auditoria_id;

/* Evidencia 3: log de errores de las pruebas 08 y 09 */
SELECT error_id, fecha_hora, usuario_sql, lote_id, objeto, linea, numero_error, mensaje
FROM aud.Log_Errores
WHERE lote_id IN (@lote_c, @lote_d)
ORDER BY error_id;

/* ---------------------------------------------------------------------------
   LIMPIEZA FINAL (solo lotes demo). La auditoria y el log de errores se conservan.
   --------------------------------------------------------------------------- */
IF @limpiar_al_final = 1
BEGIN
    DELETE h FROM salud.IRA_Hechos AS h JOIN aud.Lote_Carga AS l ON l.lote_id = h.lote_id WHERE l.es_demo = 1;
    DELETE h FROM salud.EDA_Hechos AS h JOIN aud.Lote_Carga AS l ON l.lote_id = h.lote_id WHERE l.es_demo = 1;
    DELETE s FROM stg.IRA_Staging  AS s JOIN aud.Lote_Carga AS l ON l.lote_id = s.lote_id WHERE l.es_demo = 1;
    DELETE s FROM stg.EDA_Staging  AS s JOIN aud.Lote_Carga AS l ON l.lote_id = s.lote_id WHERE l.es_demo = 1;
    DELETE c FROM stg.Registros_Cuarentena AS c JOIN aud.Lote_Carga AS l ON l.lote_id = c.lote_id WHERE l.es_demo = 1;
    DELETE FROM aud.Lote_Carga WHERE es_demo = 1;
END


