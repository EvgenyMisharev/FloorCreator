#requires -Version 7.0
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
foreach ($variant in 'FloorCreator', 'FloorCreatorSpectrum') {
    $command = Get-Content "$root/$variant/FloorCreatorCommand.cs" -Raw
    $automatic = $command.Substring($command.IndexOf('else if (floorCreationOptionSelectedName == "rbt_CreateFromParameter")'))
    if ($automatic.Contains('ROOM_FINISH_FLOOR')) { throw "$variant still reads built-in Floor Finish." }
    $resolve = $automatic.IndexOf('RoomFloorTypeResolver.Resolve')
    $transaction = $automatic.IndexOf('new TransactionGroup')
    if ($resolve -lt 0 -or $transaction -le $resolve) {
        throw "$variant must resolve all requested room keys before editing floors."
    }
    if ([regex]::Matches($automatic, 'typesByRoom\.TryGetValue\(room\.Id').Count -ne 2) {
        throw "$variant must use the resolved type for selected rooms and the whole project."
    }
}
$adapter = Get-Content "$root/FloorCreator/CitrusFinishAdapter.cs" -Raw
if ($adapter.Contains('ROOM_FINISH_FLOOR') -or !$adapter.Contains('RoomFloorTypeResolver.Resolve') -or
    !$adapter.Contains('"typeFromRoomSource": "roomKeyScheduleRowName"')) { throw 'Incorrect adapter contract.' }

# Compile the actual resolver against the subset of the Revit API it uses.
$resolver = Get-Content "$root/FloorCreator/RoomFloorTypeResolver.cs" -Raw
$fixture = @'
namespace Autodesk.Revit.DB {
    public enum BuiltInCategory { OST_Rooms = -2000160 }
    public enum BuiltInParameter { WINDOW_TYPE_ID, REF_TABLE_ELEM_NAME }
    public enum StorageType { ElementId, String }
    public sealed class ElementId {
        readonly int value;
        public static readonly ElementId InvalidElementId = new ElementId(-1);
        public ElementId(int value) { this.value = value; }
        public ElementId(BuiltInCategory category) : this((int)category) {}
        public override bool Equals(object obj) => obj is ElementId && ((ElementId)obj).value == value;
        public override int GetHashCode() => value;
        public override string ToString() => value.ToString();
    }
    public class Parameter {
        public StorageType StorageType; public string Text; public ElementId Id;
        public ElementId AsElementId() => Id;
        public string AsString() => Text;
    }
    public class Element {
        public string Name; public ElementId Id;
        public Dictionary<BuiltInParameter,Parameter> Fields = new Dictionary<BuiltInParameter,Parameter>();
        public Parameter get_Parameter(BuiltInParameter key) => Fields.ContainsKey(key) ? Fields[key] : null;
    }
    public class FloorType : Element {}
    public class ScheduleDefinition { public bool IsKeySchedule; public ElementId CategoryId; }
    public class ViewSchedule : Element { public bool IsTemplate; public ScheduleDefinition Definition; public string KeyScheduleParameterName; }
    public class Document {
        public List<Element> Views = new List<Element>();
        public Dictionary<ElementId,List<Element>> Rows = new Dictionary<ElementId,List<Element>>();
    }
    public class FilteredElementCollector : List<Element>, IDisposable {
        public FilteredElementCollector(Document doc) : base(doc.Views) {}
        public FilteredElementCollector(Document doc, ElementId view) : base(doc.Rows[view]) {}
        public FilteredElementCollector OfClass(Type type) { RemoveAll(x => !type.IsInstanceOfType(x)); return this; }
        public FilteredElementCollector WhereElementIsNotElementType() => this;
        public void Dispose() {}
    }
}
namespace Autodesk.Revit.DB.Architecture {
    public class Room : Element {
        public string Number;
        public List<Parameter> Parameters = new List<Parameter>();
        public IList<Parameter> GetParameters(string name) => name == "АР_ТипПола_Ключ" ? Parameters : new List<Parameter>();
    }
}
namespace FloorCreator {
    public static class RoomKeyProbe {
        static ElementId Id(int value) => new ElementId(value);
        static Parameter Text(string value) => new Parameter { StorageType = StorageType.String, Text = value };
        static Parameter Ref(int value) => new Parameter { StorageType = StorageType.ElementId, Id = Id(value) };
        static Room RoomAt(int id, params Parameter[] values) {
            var room = new Room { Id = Id(id), Number = id.ToString() };
            room.Parameters.AddRange(values); return room;
        }
        static FloorType Floor(int id, string mark) {
            var type = new FloorType { Id = Id(id) };
            type.Fields[BuiltInParameter.WINDOW_TYPE_ID] = Text(mark); return type;
        }
        static ViewSchedule Schedule(int id, int category = (int)BuiltInCategory.OST_Rooms) => new ViewSchedule {
            Id = Id(id), KeyScheduleParameterName = "АР_ТипПола_Ключ",
            Definition = new ScheduleDefinition { IsKeySchedule = true, CategoryId = Id(category) }
        };
        static Element Row(int id, string label) {
            var row = new Element { Id = Id(id), Name = label };
            row.Fields[BuiltInParameter.REF_TABLE_ELEM_NAME] = Text(label); return row;
        }
        static void Reject(Action action, string scenario) {
            try { action(); } catch (ArgumentException) { return; }
            throw new Exception("Invalid input accepted: " + scenario);
        }
        public static void Check() {
            var doc = new Document();
            var schedule = Schedule(10); doc.Views.Add(schedule);
            doc.Rows[schedule.Id] = new List<Element> { Row(101, "01А"), Row(102, "2"), Row(103, " ") };
            var foreign = Schedule(11, 999); doc.Views.Add(foreign);
            doc.Rows[foreign.Id] = new List<Element> { Row(104, "2") };
            var types = new[] {Floor(301, "01А"), Floor(302, "2"), Floor(303, "01а"), Floor(304, "1А")};
            var rooms = new[] {RoomAt(201, Ref(102)), RoomAt(202, Ref(101)), RoomAt(203, Ref(101))};
            var resolved = RoomFloorTypeResolver.Resolve(doc, rooms, types);
            if (resolved.Count != 3 || resolved[rooms[0].Id] != types[1] ||
                resolved[rooms[1].Id] != types[0] || resolved[rooms[2].Id] != types[0]) throw new Exception("Wrong floor type.");
            foreach (var room in new[] {RoomAt(204), RoomAt(204, Ref(-1)), RoomAt(204, Ref(999)), RoomAt(204, Text("2")),
                RoomAt(204, Ref(101), Ref(102)), RoomAt(204, Ref(104)), RoomAt(204, Ref(103))}) {
                Reject(() => RoomFloorTypeResolver.Resolve(doc, new[]{rooms[0], room}, types), "invalid parameter/row");
            }
            Reject(() => RoomFloorTypeResolver.Resolve(doc, rooms, new[]{types[1], types[2], types[3]}), "case/leading zero");
            Reject(() => RoomFloorTypeResolver.Resolve(doc, rooms, types.Concat(new[]{Floor(305,"2")})), "ambiguous type mark");
            var second = Schedule(12); doc.Views.Add(second); doc.Rows[second.Id] = new List<Element>();
            Reject(() => RoomFloorTypeResolver.Resolve(doc, rooms, types), "ambiguous schedule");
            doc.Views.Remove(second); doc.Views.Remove(schedule);
            Reject(() => RoomFloorTypeResolver.Resolve(doc, rooms, types), "missing room key schedule");
        }
    }
}
'@
Add-Type -TypeDefinition ($resolver + [Environment]::NewLine + $fixture)
[FloorCreator.RoomKeyProbe]::Check()
Write-Output 'Room floor key resolution passed for UI, Spectrum and typeFromRoom.'
