import { useState, useEffect, useRef } from "react";
import {
  PackageOpen,
  Send,
  User,
  Lock,
  ChevronRight,
  ChevronLeft,
  ChevronDown,
  Check,
  Trash2,
  Plus,
} from "lucide-react";
import { toast } from "sonner";
import { useNavigate } from "react-router";
import { api, errorMessage, type FormOptions, type RequestableItem } from "../../lib/api";

interface RequestItem {
  id: string; // item code, as shown
  itemId?: string; // the item's uuid once one is picked
  itemDescription: string;
  unitOfMeasure: string;
  quantity: number;
  suggestions?: string[];
  showSuggestions?: boolean;
  suggestionsFor?: "id" | "description"; // Track which field has suggestions
}

interface PersonalInfo {
  fullName: string;
  userType: "student" | "faculty" | "";
  studentNumber: string;
  facultyId: string;
  college: string;
  department: string;
}

export function UserRequestPage() {
  const navigate = useNavigate();
  const [currentStep, setCurrentStep] = useState(1);
  const [submitting, setSubmitting] = useState(false);
  const debounceTimersRef = useRef<
    Record<string, ReturnType<typeof setTimeout>>
  >({});

  // Cleanup debounce timers on component unmount
  useEffect(() => {
    return () => {
      Object.values(debounceTimersRef.current).forEach((timer) =>
        clearTimeout(timer),
      );
    };
  }, []);

  const [personalInfo, setPersonalInfo] = useState<PersonalInfo>({
    fullName: "",
    userType: "",
    studentNumber: "",
    facultyId: "+63 ",
    college: "",
    department: "",
  });

  // College and office lists come from Settings (C15).
  const [formOptions, setFormOptions] = useState<FormOptions | null>(null);
  const [refNo, setRefNo] = useState<string | null>(null);
  useEffect(() => {
    api
      .formOptions()
      .then(setFormOptions)
      .catch((e) => toast.error(errorMessage(e)));
  }, []);

  const [items, setItems] = useState<RequestItem[]>([
    {
      id: "",
      itemDescription: "",
      unitOfMeasure: "",
      quantity: 1,
      suggestions: [],
      showSuggestions: false,
      suggestionsFor: undefined,
    },
  ]);

  // State for available inventory items
  const [availableItems, setAvailableItems] = useState<RequestableItem[]>([]);
  const [loadingItems, setLoadingItems] = useState(false);
  const [activeDropdown, setActiveDropdown] = useState<{
    type: "id" | "description";
    index: number;
  } | null>(null);

  const [dropdownPortal, setDropdownPortal] = useState<{
    type: "id" | "description";
    index: number;
    left: number;
    top: number;
    width: number;
  } | null>(null);

  // Update dropdown position on scroll
  useEffect(() => {
    if (!activeDropdown || !dropdownPortal) return;

    const handleScroll = () => {
      const buttons = document.querySelectorAll(
        `[data-dropdown-button="${activeDropdown.type}-${activeDropdown.index}"]`,
      );
      if (buttons.length === 0) return;

      const button = buttons[0] as HTMLElement;
      const rect = button.getBoundingClientRect();

      setDropdownPortal((prev) =>
        prev
          ? {
              ...prev,
              left: rect.left,
              top: rect.bottom + 8,
            }
          : null,
      );
    };

    window.addEventListener("scroll", handleScroll, true);
    return () => window.removeEventListener("scroll", handleScroll, true);
  }, [activeDropdown, dropdownPortal]);

  const handleDropdownButtonClick = (
    type: "id" | "description",
    index: number,
    event: any,
  ) => {
    const target = event.currentTarget as HTMLElement;
    const rect = target.getBoundingClientRect();

    if (activeDropdown?.type === type && activeDropdown.index === index) {
      setActiveDropdown(null);
      setDropdownPortal(null);
      return;
    }

    setActiveDropdown({ type, index });
    setDropdownPortal({
      type,
      index,
      left: rect.left,
      top: rect.bottom + 8,
      width: Math.max(rect.width, 320),
    });
  };

  // Fetch available inventory items when the user type or department changes.
  useEffect(() => {
    if (!personalInfo.userType) return;
    if (personalInfo.userType === "faculty" && !personalInfo.department) return;
    fetchAvailableItems();
  }, [personalInfo.userType, personalInfo.department]);

  const fetchAvailableItems = async () => {
    if (!personalInfo.userType) return;

    setLoadingItems(true);
    try {
      // The database decides which items this requester may ask for
      // (section by requester type, office-staff items by department).
      const data = await api.requestableItems(
        personalInfo.userType,
        personalInfo.userType === "faculty" ? personalInfo.department : null,
      );
      setAvailableItems(data);
    } catch (error) {
      toast.error(errorMessage(error));
    } finally {
      setLoadingItems(false);
    }
  };

  const handleAddItem = () => {
    setItems([
      ...items,
      {
        id: "",
        itemDescription: "",
        unitOfMeasure: "",
        quantity: 1,
        suggestions: [],
        showSuggestions: false,
        suggestionsFor: undefined,
      },
    ]);
  };

  const handleRemoveItem = (index: number) => {
    if (items.length > 1) {
      setItems(items.filter((_, idx) => idx !== index));
    }
  };

  // Suggestions: filter the items already loaded for this requester.
  const lookupInventoryItem = async (
    searchValue: string,
    searchBy: "id" | "description",
  ) => {
    const q = searchValue.trim().toLowerCase();
    if (!q) return null;
    return availableItems
      .filter((i) =>
        (searchBy === "id" ? i.item_code : i.description)
          .toLowerCase()
          .includes(q),
      )
      .slice(0, 10);
  };

  const handleItemChange = (
    itemIndex: number,
    field: keyof RequestItem,
    value: string | number,
  ) => {
    // If clearing id or itemDescription completely, clear all related fields
    if ((field === "id" || field === "itemDescription") && value === "") {
      setItems((prevItems) =>
        prevItems.map((item, idx) =>
          idx === itemIndex
            ? {
                ...item,
                id: "",
                itemId: undefined,
                itemDescription: "",
                unitOfMeasure: "",
                quantity: 1,
                suggestions: [],
                showSuggestions: false,
                suggestionsFor: undefined,
              }
            : item,
        ),
      );
      return;
    }

    // Check if id or itemDescription was modified after a selection (digit/word removed/changed)
    let shouldClearRelatedFields = false;
    if (
      field === "itemDescription" &&
      typeof value === "string" &&
      value.trim() !== ""
    ) {
      const currentItem = items[itemIndex];
      // If there was a description before and it's different now, clear related fields
      if (
        currentItem.itemDescription &&
        currentItem.itemDescription !== value &&
        currentItem.id
      ) {
        shouldClearRelatedFields = true;
      }
    }
    if (field === "id" && typeof value === "string" && value.trim() !== "") {
      const currentItem = items[itemIndex];
      // If there was an id before and it's different now, clear related fields
      if (
        currentItem.id &&
        currentItem.id !== value &&
        currentItem.itemDescription
      ) {
        shouldClearRelatedFields = true;
      }
    }

    // Update the field value
    let updatedItems = items.map((item, idx) => {
      if (idx === itemIndex) {
        let updatedItem = { ...item, [field]: value };
        // If id or description was modified, also clear related fields
        if (
          shouldClearRelatedFields &&
          (field === "itemDescription" || field === "id")
        ) {
          updatedItem = {
            ...updatedItem,
            id: field === "id" ? (value as string) : "",
            itemId: undefined,
            itemDescription:
              field === "itemDescription" ? (value as string) : "",
            unitOfMeasure: "",
            quantity: 1,
          };
        }
        return updatedItem;
      }
      return item;
    });
    setItems(updatedItems);

    // Only debounce lookup for id and itemDescription
    if (
      (field === "id" || field === "itemDescription") &&
      typeof value === "string"
    ) {
      const timerKey = `${itemIndex}-${field}`;

      // Clear previous timer for this field
      if (debounceTimersRef.current[timerKey]) {
        clearTimeout(debounceTimersRef.current[timerKey]);
      }

      // Set new debounced timer (300ms delay)
      debounceTimersRef.current[timerKey] = setTimeout(() => {
        (async () => {
          if (value.trim()) {
            const results = await lookupInventoryItem(
              value,
              field === "id" ? "id" : "description",
            );

            setItems((prevItems) =>
              prevItems.map((item, idx) =>
                idx === itemIndex
                  ? {
                      ...item,
                      suggestions: results
                        ? results.map((r) =>
                            field === "id" ? r.item_code : r.description,
                          )
                        : [],
                      showSuggestions: !!(results && results.length > 0),
                      suggestionsFor: field === "id" ? "id" : "description",
                    }
                  : item,
              ),
            );
          } else {
            // Clear suggestions if field is empty
            setItems((prevItems) =>
              prevItems.map((item, idx) =>
                idx === itemIndex
                  ? {
                      ...item,
                      suggestions: [],
                      showSuggestions: false,
                      suggestionsFor: undefined,
                    }
                  : item,
              ),
            );
          }
        })();
      }, 300); // 300ms debounce delay
    }
  };

  const pickItem = (itemIndex: number, picked: RequestableItem | undefined) => {
    if (!picked) return;
    if (picked.on_hand <= 0) {
      toast.error(
        "Selected item is currently unavailable (out of stock). Please choose another item.",
      );
      return;
    }
    if (items.some((it, idx) => idx !== itemIndex && it.itemId === picked.id)) {
      toast.error("That item is already in your list.");
      return;
    }
    setItems((prev) =>
      prev.map((item, idx) =>
        idx === itemIndex
          ? {
              ...item,
              id: picked.item_code,
              itemId: picked.id,
              itemDescription: picked.description,
              unitOfMeasure: picked.unit_name || "",
              quantity: 1,
              suggestions: [],
              showSuggestions: false,
              suggestionsFor: undefined,
            }
          : item,
      ),
    );
  };

  const selectSuggestion = (
    itemIndex: number,
    suggestion: string,
    searchBy: "id" | "description",
  ) => {
    pickItem(
      itemIndex,
      availableItems.find((i) =>
        searchBy === "id" ? i.item_code === suggestion : i.description === suggestion,
      ),
    );
  };

  const selectFromDropdown = (itemIndex: number, selectedCode: string) => {
    pickItem(
      itemIndex,
      availableItems.find((i) => i.item_code === selectedCode),
    );
    setActiveDropdown(null);
  };

  const validateStep1 = () => {
    if (!personalInfo.fullName || !personalInfo.userType) {
      toast.error("Please fill in all required fields");
      return false;
    }
    if (
      personalInfo.userType === "student" &&
      (!personalInfo.studentNumber || !personalInfo.college)
    ) {
      toast.error("Please enter your student number and college");
      return false;
    }
    if (personalInfo.userType === "faculty" && !personalInfo.department) {
      toast.error("Please enter your department");
      return false;
    }
    return true;
  };

  const validateStep2 = () => {
    const hasEmptyItems = items.some(
      (item) =>
        !item.itemId ||
        !item.itemDescription ||
        !item.unitOfMeasure ||
        item.quantity < 1,
    );
    if (hasEmptyItems) {
      toast.error("Please fill in all item details and select a quantity");
      return false;
    }
    const ids = items.map((item) => item.itemId);
    if (new Set(ids).size !== ids.length) {
      toast.error("The same item is listed twice. Combine them into one line.");
      return false;
    }
    return true;
  };

  const handleSubmitToSupabase = async () => {
    setSubmitting(true);

    try {
      // Friendly check before sending; the database checks everything again.
      for (const item of items) {
        const inv = availableItems.find((i) => i.id === item.itemId);
        if (!inv) {
          toast.error(`Item "${item.id}" is not available to you.`);
          return;
        }
        if (inv.on_hand < item.quantity) {
          toast.error(
            `Requested quantity for "${inv.description}" exceeds available stock (${inv.on_hand}).`,
          );
          return;
        }
      }

      const result = await api.submitRequest({
        requester_name: personalInfo.fullName.trim(),
        requester_type: personalInfo.userType as "student" | "faculty",
        items: items.map((item) => ({ item_id: item.itemId!, qty: item.quantity })),
        student_no:
          personalInfo.userType === "student" ? personalInfo.studentNumber : null,
        contact_no:
          personalInfo.userType === "faculty" ? personalInfo.facultyId.trim() : null,
        college: personalInfo.userType === "student" ? personalInfo.college : null,
        department:
          personalInfo.userType === "faculty" ? personalInfo.department : null,
      });

      setRefNo(result?.ref_no ?? null);
      toast.success("Request submitted and is pending review!");
      setCurrentStep(3);
    } catch (error) {
      toast.error(errorMessage(error));
      // Stock may have changed since the list was loaded
      fetchAvailableItems();
    } finally {
      setSubmitting(false);
    }
  };

  const handleNextStep = () => {
    if (currentStep === 1 && validateStep1()) {
      setCurrentStep(2);
    } else if (currentStep === 2 && validateStep2()) {
      handleSubmitToSupabase();
    }
  };

  const handlePrevStep = () => {
    if (currentStep > 1) {
      // Clear items when going back from step 2 to step 1
      if (currentStep === 2) {
        setItems([
          {
            id: "",
            itemDescription: "",
            unitOfMeasure: "",
            quantity: 1,
            suggestions: [],
            showSuggestions: false,
            suggestionsFor: undefined,
          },
        ]);
        // Clear personal info as well
        setPersonalInfo({
          fullName: "",
          userType: "",
          studentNumber: "",
          facultyId: "+63 ",
          college: "",
          department: "",
        });
      }
      setCurrentStep(currentStep - 1);
    }
  };

  const handleStartNewRequest = () => {
    setCurrentStep(1);
    setPersonalInfo({
      fullName: "",
      userType: "",
      studentNumber: "",
      facultyId: "+63 ",
      college: "",
      department: "",
    });
    setItems([
      {
        id: "",
        itemDescription: "",
        unitOfMeasure: "",
        quantity: 1,
        suggestions: [],
        showSuggestions: false,
        suggestionsFor: undefined,
      },
    ]);
  };

  return (
    <div className="min-h-screen bg-gray-50">
      {/* Header */}
      <header className="bg-[#4A89B0] shadow-sm">
        <div className="max-w-7xl mx-auto px-4 sm:px-6 lg:px-8 py-6">
          <div className="flex items-center gap-3">
            <div className="bg-white p-3 rounded-lg">
              <PackageOpen className="w-8 h-8 text-[#4A89B0]" />
            </div>
            <div>
              <h1 className="text-3xl font-bold text-white">
                Requisition and Issue System
              </h1>
              <p className="text-white/80">Submit your material requests</p>
            </div>
          </div>
        </div>
      </header>

      {/* Main Content */}
      <div className="max-w-5xl mx-auto px-4 sm:px-6 lg:px-8 py-8">
        {/* Progress Indicator */}
        <div className="bg-white rounded-lg shadow-sm p-6 mb-6">
          <div className="flex items-center justify-between">
            {[1, 2, 3].map((step, index) => (
              <>
                <div key={step} className="flex items-center gap-2">
                  <div
                    className={`w-10 h-10 rounded-full flex items-center justify-center font-semibold ${
                      currentStep >= step
                        ? "bg-[#4A89B0] text-white"
                        : "bg-gray-200 text-gray-600"
                    }`}
                  >
                    {step}
                  </div>
                  <span
                    className={`font-medium ${currentStep >= step ? "text-gray-900" : "text-gray-500"}`}
                  >
                    {step === 1
                      ? "Personal Info"
                      : step === 2
                        ? "Request Materials"
                        : "Confirmation"}
                  </span>
                </div>
                {index < 2 && (
                  <div className="flex-1 h-1 mx-4 bg-gray-200">
                    <div
                      className={`h-full transition-all ${currentStep > step ? "bg-[#4A89B0] w-full" : "w-0"}`}
                    />
                  </div>
                )}
              </>
            ))}
          </div>
        </div>

        {/* Step Content */}
        <div className="bg-white rounded-2xl shadow-xl p-8 lg:p-12">
          {/* Step 1: Personal Information */}
          {currentStep === 1 && (
            <div className="space-y-6">
              <div>
                <h2 className="text-2xl font-bold text-gray-900 mb-2">
                  Personal Information
                </h2>
                <p className="text-gray-600">
                  Please provide your details to continue
                </p>
              </div>
              <div className="space-y-4">
                <div>
                  <label className="block text-sm font-medium text-gray-700 mb-2">
                    Full Name *
                  </label>
                  <div className="relative">
                    <User className="absolute left-3 top-1/2 -translate-y-1/2 w-5 h-5 text-gray-400" />
                    <input
                      type="text"
                      value={personalInfo.fullName}
                      onChange={(e) => {
                        const filtered = e.target.value.replace(
                          /[^a-zA-Z\s]/g,
                          "",
                        );
                        setPersonalInfo({
                          ...personalInfo,
                          fullName: filtered,
                        });
                      }}
                      className="w-full pl-10 pr-4 py-3 border border-gray-300 rounded-lg focus:ring-2 focus:ring-[#4A89B0] focus:border-transparent"
                      placeholder="Enter your full name"
                    />
                  </div>
                </div>

                <div>
                  <label className="block text-sm font-medium text-gray-700 mb-2">
                    I am a *
                  </label>
                  <div className="grid grid-cols-2 gap-4">
                    <button
                      type="button"
                      onClick={() =>
                        setPersonalInfo({
                          ...personalInfo,
                          userType: "student",
                          facultyId: "",
                        })
                      }
                      className={`py-3 px-4 rounded-lg border-2 font-medium transition-all ${
                        personalInfo.userType === "student"
                          ? "border-[#4A89B0] bg-blue-50 text-[#4A89B0]"
                          : "border-gray-300 bg-white text-gray-700 hover:border-gray-400"
                      }`}
                    >
                      Student
                    </button>
                    <button
                      type="button"
                      onClick={() =>
                        setPersonalInfo({
                          ...personalInfo,
                          userType: "faculty",
                          studentNumber: "",
                          facultyId: "+63 ",
                        })
                      }
                      className={`py-3 px-4 rounded-lg border-2 font-medium transition-all ${
                        personalInfo.userType === "faculty"
                          ? "border-[#4A89B0] bg-blue-50 text-[#4A89B0]"
                          : "border-gray-300 bg-white text-gray-700 hover:border-gray-400"
                      }`}
                    >
                      Employee
                    </button>
                  </div>
                </div>

                {personalInfo.userType === "student" && (
                  <div>
                    <label className="block text-sm font-medium text-gray-700 mb-2">
                      Student Number *
                    </label>
                    <input
                      type="text"
                      value={personalInfo.studentNumber}
                      onChange={(e) => {
                        let value = e.target.value.replace(/[^0-9]/g, "");

                        // Add dash after 4 digits
                        if (value.length > 4) {
                          value = value.slice(0, 4) + "-" + value.slice(4);
                        }

                        setPersonalInfo({
                          ...personalInfo,
                          studentNumber: value,
                        });
                      }}
                      maxLength={10}
                      className="w-full px-4 py-3 border border-gray-300 rounded-lg focus:ring-2 focus:ring-[#4A89B0] focus:border-transparent"
                      placeholder="XXXX-XXXXX"
                    />
                  </div>
                )}

                {personalInfo.userType === "faculty" && (
                  <div>
                    <label className="block text-sm font-medium text-gray-700 mb-2">
                      Phone Number
                    </label>
                    <input
                      type="text"
                      value={personalInfo.facultyId}
                      onChange={(e) => {
                        // Extract only digits from the entire input
                        const allDigits = e.target.value.replace(/\D/g, "");

                        // Remove the leading 63 if present (user shouldn't be able to change it)
                        let userDigits = allDigits.startsWith("63")
                          ? allDigits.slice(2)
                          : allDigits;

                        // Enforce max length of 10 digits
                        if (userDigits.length > 10) {
                          userDigits = userDigits.slice(0, 10);
                        }

                        // Format as +63 XXX XXX XXXX
                        let formatted = "+63";
                        if (userDigits.length > 0) {
                          formatted += " " + userDigits.slice(0, 3);
                          if (userDigits.length > 3) {
                            formatted += " " + userDigits.slice(3, 6);
                          }
                          if (userDigits.length > 6) {
                            formatted += " " + userDigits.slice(6, 10);
                          }
                        } else {
                          formatted += " ";
                        }

                        setPersonalInfo({
                          ...personalInfo,
                          facultyId: formatted,
                        });
                      }}
                      maxLength={17}
                      className="w-full px-4 py-3 border border-gray-300 rounded-lg focus:ring-2 focus:ring-[#4A89B0] focus:border-transparent"
                      placeholder="+63 XXX XXX XXXX"
                    />
                  </div>
                )}

                {personalInfo.userType === "student" && (
                  <div>
                    <label className="block text-sm font-medium text-gray-700 mb-2">
                      College *
                    </label>
                    <select
                      value={personalInfo.college}
                      onChange={(e) =>
                        setPersonalInfo({
                          ...personalInfo,
                          college: e.target.value,
                        })
                      }
                      className="w-full px-4 py-3 border border-gray-300 rounded-lg focus:ring-2 focus:ring-[#4A89B0] focus:border-transparent"
                    >
                      <option value="" disabled hidden>
                        Select college
                      </option>
                      {(formOptions?.colleges ?? []).map((c) => (
                        <option key={c} value={c}>
                          {c}
                        </option>
                      ))}
                    </select>
                  </div>
                )}

                {personalInfo.userType === "faculty" && (
                  <div>
                    <label className="block text-sm font-medium text-gray-700 mb-2">
                      Department *
                    </label>
                    <select
                      value={personalInfo.department}
                      onChange={(e) =>
                        setPersonalInfo({
                          ...personalInfo,
                          department: e.target.value,
                        })
                      }
                      className="w-full px-4 py-3 border border-gray-300 rounded-lg focus:ring-2 focus:ring-[#4A89B0] focus:border-transparent"
                    >
                      <option value="" disabled hidden>
                        Select department
                      </option>
                      <optgroup label="-- Office --">
                        {(formOptions?.offices ?? []).map((d) => (
                          <option key={d} value={d}>
                            {d}
                          </option>
                        ))}
                      </optgroup>
                      {(formOptions?.full_access_departments ?? []).length > 0 && (
                        <optgroup label="-- Utility --">
                          {(formOptions?.full_access_departments ?? []).map((d) => (
                            <option key={d} value={d}>
                              {d}
                            </option>
                          ))}
                        </optgroup>
                      )}
                    </select>
                  </div>
                )}
              </div>

              <div className="flex justify-end pt-4">
                <button
                  type="button"
                  onClick={handleNextStep}
                  className="bg-[#4A89B0] text-white px-6 py-3 rounded-lg hover:bg-[#3776A0] transition-colors flex items-center gap-2"
                >
                  Next: Request Materials
                  <ChevronRight className="w-5 h-5" />
                </button>
              </div>
            </div>
          )}

          {/* Step 2: Request Materials */}
          {currentStep === 2 && (
            <div className="space-y-6">
              <div>
                <h2 className="text-2xl font-bold text-gray-900 mb-2">
                  Request Materials
                </h2>
                <p className="text-gray-600">
                  Add the items you need. You can either select from the
                  dropdown or manually enter item details.
                </p>
              </div>

              <div className="overflow-x-auto border border-gray-200 rounded-lg">
                <table className="w-full">
                  <thead>
                    <tr className="border-b-2 border-gray-300">
                      <th className="text-left py-3 px-4 font-bold text-gray-900">
                        #
                      </th>
                      <th className="text-left py-3 px-4 font-bold text-gray-900 min-w-[140px]">
                        Item No.
                      </th>
                      <th className="text-left py-3 px-4 font-bold text-gray-900 min-w-[280px]">
                        Item Description
                      </th>
                      <th className="text-left py-3 px-4 font-bold text-gray-900 min-w-[100px]">
                        Unit of Mea.
                      </th>
                      <th className="text-left py-3 px-4 font-bold text-gray-900 min-w-[80px]">
                        Quantity
                      </th>
                      <th className="py-3 px-4 w-12"></th>
                    </tr>
                  </thead>
                  <tbody>
                    {items.map((item, index) => (
                      <tr key={index} className="border-b border-gray-200">
                        <td className="py-3 px-4 text-gray-700">{index + 1}</td>
                        <td className="py-3 px-4">
                          <div className="relative">
                            <div className="flex items-center gap-2">
                              <input
                                type="text"
                                value={item.id}
                                onChange={(e) =>
                                  handleItemChange(
                                    index,
                                    "id",
                                    e.target.value
                                      .toUpperCase()
                                      .replace(/[^A-Z0-9-]/g, "")
                                      .slice(0, 20),
                                  )
                                }
                                className="w-28 px-2 py-2 bg-green-100 border border-green-300 rounded focus:ring-2 focus:ring-indigo-600 focus:border-transparent outline-none text-sm font-mono"
                                placeholder="Code"
                                aria-label={`Item code ${index + 1}`}
                              />
                              <button
                                type="button"
                                onClick={(e) =>
                                  handleDropdownButtonClick("id", index, e)
                                }
                                data-dropdown-button={`id-${index}`}
                                className="h-9 w-9 rounded border border-blue-300 bg-white text-blue-600 hover:bg-blue-100 hover:scale-110 transition-all flex items-center justify-center"
                                aria-label="Open item ID picker"
                              >
                                <ChevronDown className="w-4 h-4" />
                              </button>
                            </div>

                            {activeDropdown?.type === "id" &&
                              activeDropdown.index === index &&
                              dropdownPortal?.type === "id" &&
                              dropdownPortal.index === index && (
                                <div
                                  className="z-50 rounded border border-gray-200 bg-white shadow-lg"
                                  style={{
                                    position: "fixed",
                                    left: `${dropdownPortal.left}px`,
                                    top: `${dropdownPortal.top}px`,
                                    minWidth: `${dropdownPortal.width}px`,
                                    maxHeight: 240,
                                    overflowY: "auto",
                                  }}
                                >
                                  {availableItems
                                    .filter(
                                      (invItem) =>
                                        items[index].itemId === invItem.id ||
                                        !items.some(
                                          (item, idx) =>
                                            idx !== index &&
                                            item.itemId === invItem.id,
                                        ),
                                    )
                                    .map((invItem) => (
                                      <button
                                        key={invItem.item_code}
                                        type="button"
                                        onClick={() =>
                                          selectFromDropdown(
                                            index,
                                            invItem.item_code,
                                          )
                                        }
                                        disabled={invItem.on_hand <= 0}
                                        className={`w-full text-left px-4 py-2 text-sm transition-colors flex items-center justify-between ${
                                          invItem.on_hand <= 0
                                            ? "text-gray-400 bg-gray-50 cursor-not-allowed"
                                            : "text-gray-900 hover:bg-blue-50 cursor-pointer"
                                        }`}
                                      >
                                        <span className="truncate pr-4">
                                          <span className="font-semibold text-gray-700 mr-2">
                                            {invItem.item_code}
                                          </span>
                                          {invItem.description}
                                        </span>
                                        <span
                                          className={`flex-shrink-0 text-xs px-2 py-1 rounded font-medium ${
                                            invItem.on_hand <= 0
                                              ? "bg-red-100 text-red-700"
                                              : "bg-green-100 text-green-700"
                                          }`}
                                        >
                                          {invItem.on_hand <= 0
                                            ? "Out of stock"
                                            : "Available"}
                                        </span>
                                      </button>
                                    ))}
                                </div>
                              )}

                            {item.showSuggestions &&
                              item.suggestionsFor === "id" &&
                              item.suggestions &&
                              item.suggestions.length > 0 && (
                                <div className="absolute top-full left-0 right-0 mt-1 bg-white border border-gray-300 rounded shadow-lg z-10">
                                  {item.suggestions.map((suggestion, idx) => (
                                    <button
                                      key={idx}
                                      type="button"
                                      onClick={() =>
                                        selectSuggestion(
                                          index,
                                          suggestion,
                                          "id",
                                        )
                                      }
                                      className="w-full text-left px-3 py-2 text-sm hover:bg-blue-100 border-b border-gray-200 last:border-b-0"
                                    >
                                      {suggestion}
                                    </button>
                                  ))}
                                </div>
                              )}
                          </div>
                        </td>
                        <td className="py-3 px-4 relative">
                          <div className="relative">
                            <div className="flex items-center gap-2">
                              <input
                                type="text"
                                value={item.itemDescription}
                                onChange={(e) =>
                                  handleItemChange(
                                    index,
                                    "itemDescription",
                                    e.target.value,
                                  )
                                }
                                className="w-full px-3 py-2 bg-green-100 border border-green-300 rounded focus:ring-2 focus:ring-indigo-600 focus:border-transparent"
                                placeholder="Enter item description"
                              />
                              <button
                                type="button"
                                onClick={(e) =>
                                  handleDropdownButtonClick(
                                    "description",
                                    index,
                                    e,
                                  )
                                }
                                data-dropdown-button={`description-${index}`}
                                className="h-9 w-9 rounded border border-blue-300 bg-white text-blue-600 hover:bg-blue-50 flex items-center justify-center"
                                aria-label="Open item description picker"
                              >
                                <ChevronDown className="w-4 h-4" />
                              </button>
                            </div>

                            {activeDropdown?.type === "description" &&
                              activeDropdown.index === index &&
                              dropdownPortal?.type === "description" &&
                              dropdownPortal.index === index && (
                                <div
                                  className="z-50 rounded border border-gray-200 bg-white shadow-lg"
                                  style={{
                                    position: "fixed",
                                    left: `${dropdownPortal.left}px`,
                                    top: `${dropdownPortal.top}px`,
                                    minWidth: `${Math.max(dropdownPortal.width, 380)}px`,
                                    maxHeight: 240,
                                    overflowY: "auto",
                                  }}
                                >
                                  {availableItems
                                    .filter(
                                      (invItem) =>
                                        items[index].itemId === invItem.id ||
                                        !items.some(
                                          (item, idx) =>
                                            idx !== index &&
                                            item.itemId === invItem.id,
                                        ),
                                    )
                                    .map((invItem) => (
                                      <button
                                        key={invItem.item_code}
                                        type="button"
                                        onClick={() =>
                                          selectFromDropdown(
                                            index,
                                            invItem.item_code,
                                          )
                                        }
                                        disabled={invItem.on_hand <= 0}
                                        className={`w-full text-left px-4 py-2 text-sm transition-colors flex items-center justify-between ${
                                          invItem.on_hand <= 0
                                            ? "text-gray-400 bg-gray-50 cursor-not-allowed"
                                            : "text-gray-900 hover:bg-blue-50 cursor-pointer"
                                        }`}
                                      >
                                        <span className="truncate pr-4">
                                          {invItem.description}
                                          <span className="text-gray-500 ml-2 font-mono text-xs">
                                            ({invItem.item_code})
                                          </span>
                                        </span>
                                        <span
                                          className={`flex-shrink-0 text-xs px-2 py-1 rounded font-medium ${
                                            invItem.on_hand <= 0
                                              ? "bg-red-100 text-red-700"
                                              : "bg-green-100 text-green-700"
                                          }`}
                                        >
                                          {invItem.on_hand <= 0
                                            ? "Out of stock"
                                            : "Available"}
                                        </span>
                                      </button>
                                    ))}
                                </div>
                              )}

                            {item.showSuggestions &&
                              item.suggestionsFor === "description" &&
                              item.suggestions &&
                              item.suggestions.length > 0 && (
                                <div className="absolute top-full left-0 right-0 mt-1 bg-white border border-gray-300 rounded shadow-lg z-10">
                                  {item.suggestions.map((suggestion, idx) => (
                                    <button
                                      key={idx}
                                      type="button"
                                      onClick={() =>
                                        selectSuggestion(
                                          index,
                                          suggestion,
                                          "description",
                                        )
                                      }
                                      className="w-full text-left px-3 py-2 text-sm hover:bg-blue-100 border-b border-gray-200 last:border-b-0"
                                    >
                                      {suggestion}
                                    </button>
                                  ))}
                                </div>
                              )}
                          </div>
                        </td>
                        <td className="py-3 px-4">
                          <input
                            type="text"
                            value={item.unitOfMeasure}
                            readOnly
                            className="w-full px-3 py-2 bg-gray-200 border border-gray-400 rounded cursor-not-allowed text-gray-700"
                          />
                        </td>
                        <td className="py-3 px-4">
                          <input
                            type="text"
                            value={
                              item.id && item.itemDescription
                                ? item.quantity === 0
                                  ? ""
                                  : item.quantity
                                : ""
                            }
                            onChange={(e) => {
                              const value = e.target.value;
                              const numValue = parseInt(value) || 0;
                              handleItemChange(index, "quantity", numValue);
                            }}
                            onBlur={(e) => {
                              const value = parseInt(e.target.value) || 0;
                              if (value < 1) {
                                handleItemChange(index, "quantity", 1);
                              }
                            }}
                            disabled={!item.id || !item.itemDescription}
                            className={`w-full px-3 py-2 rounded focus:ring-2 focus:ring-indigo-600 focus:border-transparent ${
                              item.id && item.itemDescription
                                ? "bg-green-100 border border-green-300 cursor-default"
                                : "bg-gray-200 border border-gray-400 cursor-not-allowed text-gray-500"
                            }`}
                          />
                        </td>
                        <td className="py-3 px-4 text-center">
                          {items.length > 1 && (
                            <button
                              type="button"
                              onClick={() => handleRemoveItem(index)}
                              className="text-gray-400 hover:text-red-600 hover:scale-125 transition-all p-1"
                            >
                              <Trash2 className="w-5 h-5" />
                            </button>
                          )}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>

              <div className="flex justify-center pt-2">
                <button
                  type="button"
                  onClick={handleAddItem}
                  aria-label="Add another item"
                  title="Add another item"
                  className="bg-black text-white w-12 h-12 rounded-full flex items-center justify-center hover:bg-gray-800 hover:scale-110 hover:shadow-xl transition-all shadow-lg"
                >
                  <Plus className="w-6 h-6" />
                </button>
              </div>

              <div className="flex justify-between pt-4">
                <button
                  type="button"
                  onClick={handlePrevStep}
                  disabled={submitting}
                  className="border-2 border-gray-300 text-gray-700 px-6 py-3 rounded-lg hover:border-gray-400 transition-colors flex items-center gap-2 disabled:opacity-50"
                >
                  <ChevronLeft className="w-5 h-5" />
                  Back
                </button>
                <button
                  type="button"
                  onClick={handleNextStep}
                  disabled={submitting}
                  className="bg-[#4A89B0] text-white px-6 py-3 rounded-lg hover:bg-[#3776A0] transition-colors flex items-center gap-2 disabled:opacity-50"
                >
                  <Send className="w-5 h-5" />
                  {submitting ? "Submitting..." : "Submit Request"}
                </button>
              </div>
            </div>
          )}

          {/* Step 3: Success */}
          {currentStep === 3 && (
            <div className="text-center space-y-6 py-12">
              <div className="inline-flex items-center justify-center w-24 h-24 bg-green-100 rounded-full">
                <Check className="w-12 h-12 text-green-600" />
              </div>
              <div>
                <h2 className="text-3xl font-bold text-gray-900 mb-2">
                  Request Sent Successfully!
                </h2>
                <p className="text-lg text-gray-600">
                  Your inventory request has been submitted and is now pending
                  admin review.
                </p>
                {refNo && (
                  <p className="mt-4 text-gray-700">
                    Reference number:{" "}
                    <strong className="font-mono" data-testid="ref-no">
                      {refNo}
                    </strong>
                    <br />
                    <span className="text-sm text-gray-500">
                      Give this to the GSO staff when you pick up your items.
                    </span>
                  </p>
                )}
              </div>
              <div className="pt-6">
                <button
                  type="button"
                  onClick={handleStartNewRequest}
                  className="bg-[#4A89B0] text-white px-8 py-3 rounded-lg hover:bg-[#3776A0] transition-colors"
                >
                  Submit Another Request
                </button>
              </div>
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
