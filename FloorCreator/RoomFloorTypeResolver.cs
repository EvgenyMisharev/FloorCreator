using System;
using System.Collections.Generic;
using System.Linq;
using Autodesk.Revit.DB;
using Autodesk.Revit.DB.Architecture;

namespace FloorCreator
{
    internal static class RoomFloorTypeResolver
    {
        private const string KeyParameterName = "АР_ТипПола_Ключ";

        internal static Dictionary<ElementId, FloorType> Resolve(Document doc, IEnumerable<Room> rooms,
            IEnumerable<FloorType> floorTypes)
        {
            var roomsCategoryId = new ElementId(BuiltInCategory.OST_Rooms);
            using var views = new FilteredElementCollector(doc);
            var schedules = views.OfClass(typeof(ViewSchedule)).Cast<ViewSchedule>()
                .Where(view => !view.IsTemplate && view.Definition.IsKeySchedule &&
                    view.Definition.CategoryId.Equals(roomsCategoryId) &&
                    string.Equals(view.KeyScheduleParameterName, KeyParameterName, StringComparison.Ordinal))
                .Take(2).ToList();
            if (schedules.Count != 1)
                throw new ArgumentException($"Требуется одна ключевая спецификация помещений с параметром «{KeyParameterName}».");

            using var rows = new FilteredElementCollector(doc, schedules[0].Id);
            var rowNames = rows.WhereElementIsNotElementType()
                .ToDictionary(row => row.Id, row => row.get_Parameter(BuiltInParameter.REF_TABLE_ELEM_NAME)?.AsString());
            var marks = floorTypes.ToLookup(type => type.get_Parameter(BuiltInParameter.WINDOW_TYPE_ID)?.AsString(),
                StringComparer.Ordinal);
            var result = new Dictionary<ElementId, FloorType>();
            foreach (var room in rooms)
            {
                var parameters = room.GetParameters(KeyParameterName);
                var roomLabel = $"Помещение {room.Number} (ID {room.Id})";
                if (parameters.Count != 1 || parameters[0].StorageType != StorageType.ElementId)
                    throw new ArgumentException($"{roomLabel}. Требуется один параметр-ссылка «{KeyParameterName}».");

                var rowId = parameters[0].AsElementId();
                if (rowId == null || !rowNames.TryGetValue(rowId, out var mark) || string.IsNullOrWhiteSpace(mark))
                    throw new ArgumentException($"{roomLabel}. Выберите именованную строку в «{KeyParameterName}».");

                var candidates = marks[mark].Take(2).ToList();
                if (candidates.Count == 0)
                    throw new ArgumentException($"{roomLabel}. Для ключа «{mark}» отсутствует тип пола с такой маркой типа.");
                if (candidates.Count > 1)
                    throw new ArgumentException($"{roomLabel}. Для ключа «{mark}» найдено несколько типов пола с такой маркой типа.");
                result[room.Id] = candidates[0];
            }
            return result;
        }
    }
}
